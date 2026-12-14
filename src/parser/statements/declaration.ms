// Declaration Parsers - variable, function, import, export, type alias, enum, interface
// Uses callback injection via util.ms to avoid circular imports

import { Token, TokenKind, isIdentOrKeyword, createToken } from "../../lexer/token";
import { Node, NodeKind, ProgramData, TypeFunctionData, TypeGenericData, IdentifierData, DeclKind, ExternKind, NodeFlag, SourceLocation, createNode, makeLoc, VariableDeclData, ExternDeclData, TypeAliasDeclData, MacroDeclData, MacroInvocationData, InterfaceDeclData, FunctionDeclData, MethodDeclData, ConstructorDeclData, BlockStmtData, ClassDeclData, ImportDeclData, ExportDeclData, EnumDeclData, DestructuringDeclData, ObjectPatternData, ObjectPatternPropData, ArrayPatternData, PropertyDeclData, DecoratedDeclData, NumberLiteralData, UnaryExprData } from "../../ast/node";
import { ParserState, current, advance, isAtEnd, peek, consumeSemicolon, skipBalanced, collectTokenText, finishNode, finishOnce, finishAfter, finishToken } from "../cursor";
import { skipGenericParams, captureGenericParams, captureDeclarationTypeParams } from "../generics";
import { splitTopLevel, optionalizeTypeString } from "../../utils/string";
import { skipTypeAnnotation, captureType, parseMethodSignatureType } from "../typeAnnotation";
import { parseParamList, extractParamNames, extractParamTypes, captureOptionalType, getLastTypeExpr, skipOptionalType, getLastParsedDefaults, getLastParamTypeExprs, getLastParamLocations, getLastParamPatterns, getLastParamProps, prependParamPatterns, isIdentLike, isPropertyName, isDeclaredMemberName, liftParamModifiers } from "../util";
import { callBlockParser, callExprParser } from "./callbacks";
import { programOk, stmtKind, stmtAt, parseSource } from "./validation";
import { createDefineTable } from "../../compiler/defines";


type NodeResult = Result<Node, string>;

function makeLocFromToken(token: Token): SourceLocation {
	return makeLoc(token.line, token.column);
}

// Shared specifier list parser for import/export: { name as alias, ... }
// Assumes opening '{' already consumed. Consumes up to but not including '}'.
interface SpecifierList { names: string[]; aliases: string[]; locations: SourceLocation[]; aliasLocations: SourceLocation[]; typeNames: string[]; }

function writesTypeModifier(state: ParserState): boolean {
	const next = peek(state, 1).kind;
	return next != TokenKind.As && next != TokenKind.Comma && next != TokenKind.RBrace && next != TokenKind.From && next != TokenKind.Eof;
}

function withTypeModifier(node: Node, typeModifier: boolean): Node {
	if (typeModifier) node.flags = node.flags.incl(NodeFlag.TypeModifier);
	return node;
}

function parseSpecifierList(state: ParserState, captureImportKinds: boolean = false): SpecifierList {
	const names: string[] = [];
	const aliases: string[] = [];
	const locations: SourceLocation[] = [];
	const aliasLocations: SourceLocation[] = [];
	const typeNames: string[] = [];
	while (!isAtEnd(state) && current(state).kind != TokenKind.RBrace) {
		const typed = current(state).kind == TokenKind.Type && writesTypeModifier(state);
		if (typed) advance(state);
		const specifier = current(state);
		if (!isIdentOrKeyword(specifier.kind)) { break; }
		const specName = specifier.value;
		const at = makeLoc(specifier.line, specifier.column);
		if (typed) {
			typeNames.push(specName);
			if (captureImportKinds) state.typeOnlySpecifiers?.push(at);
		}
		locations.push(at);
		advance(state);
		if (!isAtEnd(state) && current(state).kind == TokenKind.As) {
			advance(state);
			aliases.push(current(state).value);
			aliasLocations.push(makeLoc(current(state).line, current(state).column));
			advance(state);
		} else {
			aliases.push(specName);
			aliasLocations.push(makeLoc(specifier.line, specifier.column));
		}
		names.push(specName);
		if (current(state).kind == TokenKind.Comma) {
			advance(state);
		} else {
			break;
		}
	}
	return { names, aliases, locations, aliasLocations, typeNames };
}

// ===== Variable Declaration =====
// syntax: ('const' | 'let') (ID | pattern) (':' type)? '=' expr ';'

// `static const/let/var x = …` inside a function or method body. The binding
// stays where it is written; only its storage moves to module scope, so a macro
// expanding at an expression position never has to reach the Program node.
export function parseStaticVariableDecl(state: ParserState): NodeResult {
	advance(state);
	const k = current(state).kind;
	if (k != TokenKind.Const && k != TokenKind.Let && k != TokenKind.Var) {
		return Result.err(`Expected 'const', 'let' or 'var' after 'static' at line ${current(state).line}`);
	}
	const mark = state.trailingDecls.length;
	const decl = try parseVariableDecl(state);
	decl.flags = decl.flags.incl(NodeFlag.StaticStorage);
	for (let i = mark; i < state.trailingDecls.length; i += 1) {
		state.trailingDecls[i].flags = state.trailingDecls[i].flags.incl(NodeFlag.StaticStorage);
	}
	return Result.ok(decl);
}

export function parseVariableDecl(state: ParserState): NodeResult {
	const keyword = current(state);
	advance(state);
	const first = try parseDeclarator(state, keyword, keyword);
	let last = first;
	while (current(state).kind == TokenKind.Comma) {
		advance(state);
		const next = try parseDeclarator(state, keyword, current(state));
		next.flags = next.flags.incl(NodeFlag.ContinuesList);
		state.trailingDecls.push(next);
		last = next;
	}
	consumeSemicolon(state);
	finishNode(state, last);
	return Result.ok(first);
}

function parseDeclarator(state: ParserState, keyword: Token, at: Token): NodeResult {
	// Destructuring: const { a, b } = ... or const [ x, y ] = ...
	if (current(state).kind == TokenKind.LBrace) {
		const pattern = try parseObjectPattern(state);
		const destrType = captureOptionalType(state);
		const destrTypeExpr = getLastTypeExpr();
		if (current(state).kind != TokenKind.Assign) {
			return Result.err(`Expected '=' after destructuring pattern at line ${current(state).line}`);
		}
		advance(state);
		const init = try callExprParser(state);
		const destrNode = finishNode(state, createNode(NodeKind.DestructuringDecl, {
			destrPattern: pattern,
			destrInit: init,
			destrIsConst: keyword.kind == TokenKind.Const,
			destrType,
		}, at));
		destrNode.typeExpr = destrTypeExpr;
		return Result.ok(destrNode);
	}

	if (current(state).kind == TokenKind.LBracket) {
		const pattern = try parseArrayPattern(state);
		const destrType = captureOptionalType(state);
		const destrTypeExpr = getLastTypeExpr();
		if (current(state).kind != TokenKind.Assign) {
			return Result.err(`Expected '=' after destructuring pattern at line ${current(state).line}`);
		}
		advance(state);
		const init = try callExprParser(state);
		const destrNode = finishNode(state, createNode(NodeKind.DestructuringDecl, {
			destrPattern: pattern,
			destrInit: init,
			destrIsConst: keyword.kind == TokenKind.Const,
			destrType,
		}, at));
		destrNode.typeExpr = destrTypeExpr;
		return Result.ok(destrNode);
	}

	const nameToken = current(state);
	if (!isIdentLike(nameToken)) {
		return Result.err(`Expected identifier after ${keyword.value} at line ${nameToken.line}`);
	}

	advance(state);
	// Optional type annotation: const x: number = ...
	const declType = captureOptionalType(state);
	const declTypeExpr = getLastTypeExpr();

	// Uninitialized declaration: `let x: Type;` — requires type annotation, disallowed for const
	let init: Node | null = null;
	if (current(state).kind == TokenKind.Assign) {
		advance(state);
		init = try callExprParser(state);
	} else if (declType == "") {
		return Result.err(`Expected '=' or type annotation in declaration at line ${current(state).line}`);
	} else if (keyword.kind == TokenKind.Const) {
		return Result.err(`'const' declaration must be initialized at line ${current(state).line}`);
	}

	const varNode = finishNode(state, createNode(NodeKind.VariableDecl, {
		declName: nameToken.value,
		declType,
		initializer: init as Node,
		declKind: match (keyword.kind) { TokenKind.Const => DeclKind.Const, TokenKind.Var => DeclKind.Var, _ => DeclKind.Let },
		nameLocation: makeLocFromToken(nameToken),
	}, at));
	varNode.typeExpr = declTypeExpr;
	return Result.ok(varNode);
}

// ===== Specifier List Helper =====

// ===== Helpers =====

function stripFirstParam(arr: string[]): string[] {
	const result: string[] = [];
	for (let i = 1; i < arr.length; i += 1) { result.push(arr[i]); }
	return result;
}

function stripFirstDefault(arr: Node[]): Node[] {
	const result: Node[] = [];
	for (let i = 1; i < arr.length; i += 1) { result.push(arr[i]); }
	return result;
}

function stripFirstLoc(arr: SourceLocation[]): SourceLocation[] {
	const result: SourceLocation[] = [];
	for (let i = 1; i < arr.length; i += 1) { result.push(arr[i]); }
	return result;
}

// Detect extension method `this`/`typeof` in params and append to flags.
// Mutates params[0] for instance extensions (strips "this:" prefix).
// Appends generic names. Used by both regular and extern function parsers.
function applyExtensionFlags(flags: string, params: string[], fnParamTypes: string[], genericNames: string): string {
	// Instance extension: first param has "this:" prefix
	if (params.length > 0 && params[0].length > 5 && params[0].slice(0, 5) == "this:") {
		const receiverSlot = params[0].slice(5, params[0].length);
		const receiverName = receiverSlot.startsWith("ref:") ? receiverSlot.slice(4, receiverSlot.length) : receiverSlot;
		const receiverType = fnParamTypes[0];
		if (flags == "") { flags = `ext:${receiverName}:${receiverType}`; }
		else { flags = `${flags}|ext:${receiverName}:${receiverType}`; }
		params[0] = receiverSlot;
	}
	// Static extension: first param has "typeof:" prefix
	const first = params.length > 0 && params[0].length > 7 && params[0].slice(0, 7) == "typeof:" ? 1 : 0;
	if (first == 1) {
		const staticType = params[0].slice(7, params[0].length);
		if (flags == "") { flags = `sext:${staticType}`; }
		else { flags = `${flags}|sext:${staticType}`; }
	}
	flags = liftParamModifiers(params, first, flags);
	// Encode generic param names
	if (genericNames != "") {
		if (flags == "") { flags = `gen:${genericNames}`; }
		else { flags = `${flags}|gen:${genericNames}`; }
	}
	return flags;
}

// ===== Function Declaration =====
// syntax: ('async')? 'function' ('*')? ID '(' params ')' (':' type)? block

export function parseFunctionDecl(state: ParserState): NodeResult {
	const fnToken = current(state);
	let flags = "";
	if (current(state).kind == TokenKind.Async) {
		flags = "async";
		advance(state); // consume 'async'
	}
	advance(state); // consume 'function'
	// Check for generator: function* name()
	if (!isAtEnd(state) && current(state).kind == TokenKind.Star) {
		if (flags == "async") { flags = "async_generator"; }
		else { flags = "generator"; }
		advance(state); // consume '*'
	}
	const nameToken = current(state);
	// Accept Ident, OperatorIdent (backtick-quoted: `==`, `[]`), TemplateNoSub, or contextual keywords
	if (!isIdentLike(nameToken) && !isPropertyName(nameToken) && nameToken.kind != TokenKind.TemplateNoSub && nameToken.kind != TokenKind.OperatorIdent) {
		return Result.err(`Expected function name at line ${nameToken.line}`);
	}

	advance(state);
	// Capture optional generic params: function id<T>(x: T): T
	const generics = captureDeclarationTypeParams(state);
	const genericNames = generics.names;
	if (current(state).kind != TokenKind.LParen) {
		return Result.err(`Expected '(' after function name at line ${current(state).line}`);
	}

	const raw = parseParamList(state, nameToken.value);
	const fnDefaults = getLastParsedDefaults();
	const fnParamTypeExprs = getLastParamTypeExprs();
	const fnParamLocs = getLastParamLocations();
	const fnPatterns = getLastParamPatterns();
	const params = extractParamNames(raw);
	const fnParamTypes = extractParamTypes(raw);

	// Detect extension methods and generics — single shared code path
	flags = applyExtensionFlags(flags, params, fnParamTypes, genericNames);

	// Static extensions strip the synthetic typeof param (not a runtime param)
	const isStatic = params.length > 0 && params[0].length > 7 && params[0].slice(0, 7) == "typeof:";

	// Optional return type annotation: function f(): string { ... }
	const fnReturnType = captureOptionalType(state);
	const fnReturnTypeExpr = getLastTypeExpr();

	// Overload signature (TypeScript parity): body-less declaration terminated by semicolon.
	//   function f(k: K.A): void;
	//   function f(k: K.B): void;
	//   function f(k: K): void { ... }   // implementation comes last
	let fnBody: Node;
	let fnFlagsFinal: string;
	if (!isAtEnd(state) && current(state).kind == TokenKind.Semicolon) {
		advance(state); // consume ;
		fnBody = createNode(NodeKind.BlockStmt, { statements: [] }, fnToken);
		fnFlagsFinal = flags == "" ? "overload" : `${flags}|overload`;
	} else {
		fnBody = try callBlockParser(state);
		fnBody = prependParamPatterns(fnBody, fnPatterns, fnParamLocs);
		fnFlagsFinal = flags;
	}

	const fnNode = createNode(NodeKind.FunctionDecl, {
		fnName: nameToken.value,
		params: isStatic ? stripFirstParam(params) : params,
		fnParamTypes: isStatic ? stripFirstParam(fnParamTypes) : fnParamTypes,
		fnBody,
		fnFlags: fnFlagsFinal,
		fnReturnType,
		fnDefaults: isStatic ? stripFirstDefault(fnDefaults) : fnDefaults,
		nameLocation: makeLocFromToken(nameToken),
	}, fnToken);
	fnNode.typeExpr = fnReturnTypeExpr;
	fnNode.typeExprs = fnParamTypeExprs;
	fnNode.paramLocations = isStatic ? stripFirstLoc(fnParamLocs) : fnParamLocs;
	fnNode.genericDefaults = writtenDefaults(generics.defaults);
	return Result.ok(fnNode);
}

// ===== Import Declaration =====
// syntax: 'import' '{' (ID ('as' ID)? ',')* '}' 'from' STRING ';'

export function parseImportDecl(state: ParserState): NodeResult {
	const importToken = current(state);
	advance(state);
	const next = peek(state, 1).kind;
	const typeModifier = current(state).kind == TokenKind.Type && (next == TokenKind.LBrace || next == TokenKind.Star || next == TokenKind.Ident);
	if (typeModifier) advance(state);

	// Side-effect import: import "module";
	if (current(state).kind == TokenKind.String) {
		const source = current(state).value;
		advance(state);
		consumeSemicolon(state);
		return Result.ok(createNode(NodeKind.ImportDecl, {
			importNames: [],
			importAliases: [],
			importSource: source,
			nameLocations: [],
			aliasLocations: [],
			importTypeNames: [],
		}, importToken));
	}

	// Namespace import: import * as ns from "module";
	if (current(state).kind == TokenKind.Star) {
		advance(state); // skip *
		if (current(state).kind != TokenKind.As) {
			return Result.err(`Expected 'as' after 'import *' at line ${current(state).line}`);
		}
		advance(state); // skip 'as'
		if (current(state).kind != TokenKind.Ident) {
			return Result.err(`Expected namespace name after 'import * as' at line ${current(state).line}`);
		}
		const nsName = current(state).value;
		advance(state);
		if (current(state).kind != TokenKind.From) {
			return Result.err(`Expected 'from' after 'import * as ${nsName}' at line ${current(state).line}`);
		}
		advance(state);
		if (current(state).kind != TokenKind.String) {
			return Result.err(`Expected module path string at line ${current(state).line}`);
		}
		const source = current(state).value;
		advance(state);
		consumeSemicolon(state);
		return Result.ok(withTypeModifier(createNode(NodeKind.ImportDecl, {
			importNames: ["*"], importAliases: [nsName], importSource: source, nameLocations: [], aliasLocations: [], importTypeNames: [],
		}, importToken), typeModifier));
	}

	if (current(state).kind != TokenKind.LBrace) {
		return Result.err(`Expected '{' or string after 'import' at line ${current(state).line}`);
	}

	advance(state);
	const specs = parseSpecifierList(state, true);
	const names = specs.names;
	const aliases = specs.aliases;

	if (current(state).kind != TokenKind.RBrace) {
		return Result.err(`Expected '}' after import specifiers at line ${current(state).line}`);
	}

	advance(state);
	if (current(state).kind != TokenKind.From) {
		return Result.err(`Expected 'from' after import specifiers at line ${current(state).line}`);
	}

	advance(state);
	if (current(state).kind != TokenKind.String) {
		return Result.err(`Expected module path string at line ${current(state).line}`);
	}

	const source = current(state).value;
	advance(state);
	consumeSemicolon(state);

	return Result.ok(withTypeModifier(createNode(NodeKind.ImportDecl, {
		importNames: names,
		importAliases: aliases,
		importSource: source,
		nameLocations: specs.locations,
		aliasLocations: specs.aliasLocations,
		importTypeNames: specs.typeNames,
	}, importToken), typeModifier));
}

// ===== Export Declaration =====
// syntax: 'export' (decl | '{' (ID ('as' ID)? ',')* '}' ('from' STRING)? ';')

export function parseExportDecl(state: ParserState): NodeResult {
	const exportToken = current(state);
	advance(state);
	if (!isAtEnd(state) && current(state).kind == TokenKind.At) {
		const decorators: Node[] = [];
		while (!isAtEnd(state) && current(state).kind == TokenKind.At) {
			const dec = try parseMacroInvocation(state);
			decorators.push(dec);
		}
		const exported = try parseExportBody(state, exportToken);
		return Result.ok(createNode(NodeKind.DecoratedDecl, { decorators, decoratedNode: finishOnce(state, exported) }, exportToken));
	}
	return parseExportBody(state, exportToken);
}

// An export ends where the declaration it wraps ends, which the declaration's parser may have left open.
function exportOf(state: ParserState, decl: Node, exportToken: Token): Node {
	return finishAfter(createNode(NodeKind.ExportDecl, { exportedDecl: finishOnce(state, decl) }, exportToken), decl);
}

function parseExportBody(state: ParserState, exportToken: Token): NodeResult {
	// Each branch uses const + immediate return to avoid DRC try aliasing bug
	const typeModifier = current(state).kind == TokenKind.Type && (peek(state, 1).kind == TokenKind.LBrace || peek(state, 1).kind == TokenKind.Star);
	if (typeModifier) advance(state);
	const nextKind = current(state).kind;
	// Star re-export: export * from "module";
	if (nextKind == TokenKind.Star) {
		advance(state); // skip *
		let nsAlias = "*";
		if (current(state).kind == TokenKind.As) {
			advance(state);
			if (current(state).kind != TokenKind.Ident) {
				return Result.err(`Expected namespace name after 'export * as' at line ${current(state).line}`);
			}
			nsAlias = current(state).value;
			advance(state);
		}
		if (current(state).kind != TokenKind.From) {
			return Result.err(`Expected 'from' after 'export *' at line ${current(state).line}`);
		}
		advance(state);
		if (current(state).kind != TokenKind.String) {
			return Result.err(`Expected module path string at line ${current(state).line}`);
		}
		const source = current(state).value;
		advance(state);
		consumeSemicolon(state);
		const importNode = withTypeModifier(createNode(NodeKind.ImportDecl, {
			importNames: ["*"], importAliases: [nsAlias], importSource: source, nameLocations: [], aliasLocations: [], importTypeNames: [],
		}, exportToken), typeModifier);
		return Result.ok(exportOf(state, importNode, exportToken));
	}
	// Re-export: export { X, Y } from "module";
	if (nextKind == TokenKind.LBrace) {
		advance(state); // skip '{'
		const specs = parseSpecifierList(state);
		const names = specs.names;
		const aliases = specs.aliases;
		if (current(state).kind == TokenKind.RBrace) { advance(state); }
		if (current(state).kind != TokenKind.From) {
			return Result.err(`Expected 'from' after export specifiers at line ${current(state).line}`);
		}
		advance(state);
		if (current(state).kind != TokenKind.String) {
			return Result.err(`Expected module path string at line ${current(state).line}`);
		}
		const source = current(state).value;
		advance(state);
		consumeSemicolon(state);
		const importNode = withTypeModifier(createNode(NodeKind.ImportDecl, {
			importNames: names, importAliases: aliases, importSource: source, nameLocations: specs.locations, aliasLocations: specs.aliasLocations, importTypeNames: specs.typeNames,
		}, exportToken), typeModifier);
		return Result.ok(exportOf(state, importNode, exportToken));
	}

	if (nextKind == TokenKind.Function) {
		const decl = try parseFunctionDecl(state);
		return Result.ok(exportOf(state, decl, exportToken));
	}

	if (nextKind == TokenKind.Const || nextKind == TokenKind.Let) {
		const mark = state.trailingDecls.length;
		const decl = try parseVariableDecl(state);
		for (let i = mark; i < state.trailingDecls.length; i += 1) {
			state.trailingDecls[i] = exportOf(state, state.trailingDecls[i], exportToken);
		}
		return Result.ok(exportOf(state, decl, exportToken));
	}

	if (nextKind == TokenKind.Enum) {
		const decl = try parseEnumDecl(state);
		return Result.ok(exportOf(state, decl, exportToken));
	}

	if (nextKind == TokenKind.Interface) {
		const decl = try parseInterfaceDecl(state);
		return Result.ok(exportOf(state, decl, exportToken));
	}

	if (nextKind == TokenKind.Struct) {
		const mark = state.trailingDecls.length;
		const decl = try parseStructDecl(state);
		for (let i = mark; i < state.trailingDecls.length; i += 1) {
			const getter = state.trailingDecls[i];
			if (getter.kind == NodeKind.DecoratedDecl) {
				const dd = getter.data as DecoratedDeclData;
				dd.decoratedNode = exportOf(state, dd.decoratedNode, exportToken);
			} else {
				state.trailingDecls[i] = exportOf(state, getter, exportToken);
			}
		}
		return Result.ok(exportOf(state, decl, exportToken));
	}

	if (nextKind == TokenKind.Type) {
		const decl = try parseTypeAliasDecl(state);
		return Result.ok(exportOf(state, decl, exportToken));
	}

	if (nextKind == TokenKind.Distinct) {
		return distinctModifierRemoved(state);
	}

	if (nextKind == TokenKind.Class || nextKind == TokenKind.Abstract) {
		const decl = try parseClassDecl(state);
		return Result.ok(exportOf(state, decl, exportToken));
	}

	if (nextKind == TokenKind.Actor) {
		const decl = try parseActorDecl(state);
		return Result.ok(exportOf(state, decl, exportToken));
	}

	if (nextKind == TokenKind.Macro) {
		const decl = try parseMacroDecl(state);
		return Result.ok(exportOf(state, decl, exportToken));
	}

	if (nextKind == TokenKind.Converter) {
		const decl = try parseConverterDecl(state);
		return Result.ok(exportOf(state, decl, exportToken));
	}

	if (nextKind == TokenKind.Template) {
		// parseFunctionDecl consumes the keyword token — 'template' acts like 'function'
		const decl = try parseFunctionDecl(state);
		const fd = decl.data as FunctionDeclData;
		fd.fnFlags = fd.fnFlags == "" ? "template" : fd.fnFlags + "|template";
		return Result.ok(exportOf(state, decl, exportToken));
	}

	// export async function f() {}
	if (nextKind == TokenKind.Async) {
		const decl = try parseFunctionDecl(state);
		return Result.ok(exportOf(state, decl, exportToken));
	}

	// export extern function f(): void;
	if (nextKind == TokenKind.Extern) {
		const decl = try parseExternDecl(state);
		return Result.ok(exportOf(state, decl, exportToken));
	}

	// export default <expr>;
	if (nextKind == TokenKind.Default) {
		advance(state);
		// Check if default is followed by a declaration
		const afterDefault = current(state).kind;
		if (afterDefault == TokenKind.Function) {
			const decl = try parseFunctionDecl(state);
			const exportNode = exportOf(state, decl, exportToken);
			exportNode.flags = exportNode.flags.incl(NodeFlag.ExportDefault);
			return Result.ok(exportNode);
		}
		// Otherwise treat as expression
		const expr = try callExprParser(state);
		consumeSemicolon(state);
		const exprStmt = createNode(NodeKind.ExprStmt, { expr }, exportToken);
		const exportNode = exportOf(state, exprStmt, exportToken);
		exportNode.flags = exportNode.flags.incl(NodeFlag.ExportDefault);
		return Result.ok(exportNode);
	}

	return Result.err(`Expected declaration after 'export' at line ${current(state).line}`);
}

// ===== Type Alias Declaration =====
// syntax: 'type' ID '=' type ';'

export function distinctModifierRemoved(state: ParserState): NodeResult {
	return Result.err(`'distinct type X = Y' was replaced by 'type X = distinct Y' at line ${current(state).line}`);
}

export function parseTypeAliasDecl(state: ParserState): NodeResult {
	const typeToken = current(state);

	advance(state);
	const nameToken = current(state);
	if (!isIdentLike(nameToken)) {
		return Result.err(`Expected identifier after 'type' at line ${nameToken.line}`);
	}
	advance(state);

	// Tier 3: capture optional generic params: type Box<T> = ...
	const generics = captureDeclarationTypeParams(state);
	const genericNames = generics.names;

	if (current(state).kind != TokenKind.Assign) {
		return Result.err(`Expected '=' in type alias at line ${current(state).line}`);
	}

	advance(state);

	// syntax: 'type' ID ('<' params '>')? '=' 'distinct'? type ';'
	let aliasIsDistinct = false;
	if (current(state).kind == TokenKind.Distinct) {
		advance(state);
		aliasIsDistinct = true;
	}

	// Discriminated union: type X = match (disc: EnumOrBool) { Key => { fields }, ... }
	if (current(state).kind == TokenKind.Match) {
		if (aliasIsDistinct) {
			return Result.err(`A discriminated union cannot be distinct at line ${current(state).line}`);
		}
		const decl = try parseDiscriminatedUnionDecl(state, nameToken.value, genericNames, typeToken, nameToken);
		decl.genericDefaults = generics.defaults;
		return Result.ok(decl);
	}

	if (aliasIsDistinct) {
		const afterDistinct = current(state).kind;
		if (afterDistinct == TokenKind.Semicolon || afterDistinct == TokenKind.RBrace || afterDistinct == TokenKind.Eof) {
			return Result.err(`Expected a type after 'distinct' at line ${current(state).line}`);
		}
	}

	const captured = captureType(state);
	const aliasType = captured.text;
	const aliasTypeExpr = captured.expr;
	consumeSemicolon(state);

	const aliasNode = createNode(NodeKind.TypeAliasDecl, {
		aliasName: nameToken.value,
		aliasType,
		aliasIsDistinct,
		aliasGenericParams: genericNames,
		discriminantName: "",
		discriminantType: "",
		variantKeys: [] as string[],
		variantTypes: [] as string[],
		nameLocation: makeLocFromToken(nameToken),
	}, typeToken);
	aliasNode.typeExpr = aliasTypeExpr;
	aliasNode.genericDefaults = generics.defaults;
	return Result.ok(aliasNode);
}

// ===== Discriminated Union Declaration =====
// syntax: type X = match (discName: EnumOrBool) { Key => { fields }, ... };
//         struct X = match (...) { ... };  the same arms held by value (NodeFlag.ValueUnion)
//   - Enum discriminator: keys are enum members (`MyKind.Ok`, `MyKind.Err`)
//   - Boolean discriminator: keys are `true` / `false` literals

function parseDiscriminatedUnionDecl(state: ParserState, aliasName: string, genericNames: string, typeToken: Token, aliasNameToken: Token): NodeResult {
	advance(state); // consume 'match'

	if (current(state).kind != TokenKind.LParen) {
		return Result.err(`Expected '(' after 'match' in discriminated union at line ${current(state).line}`);
	}
	advance(state); // consume '('

	const discNameToken = current(state);
	if (!isIdentLike(discNameToken)) {
		return Result.err(`Expected discriminant name in discriminated union at line ${current(state).line}`);
	}
	advance(state);

	if (current(state).kind != TokenKind.Colon) {
		return Result.err(`Expected ':' after discriminant name at line ${current(state).line}`);
	}
	advance(state); // consume ':'

	// Parse discriminant type (e.g. NodeKind)
	const discTypeStart = state.position;
	skipTypeAnnotation(state);
	const discTypeEnd = state.position;
	const discriminantType = collectTokenText(state, discTypeStart, discTypeEnd);

	if (current(state).kind != TokenKind.RParen) {
		return Result.err(`Expected ')' after discriminant type at line ${current(state).line}`);
	}
	advance(state); // consume ')'

	if (current(state).kind != TokenKind.LBrace) {
		return Result.err(`Expected '{' to start variant list at line ${current(state).line}`);
	}
	advance(state); // consume '{'

	const variantKeys: string[] = [];
	const variantTypes: string[] = [];

	while (!isAtEnd(state) && current(state).kind != TokenKind.RBrace) {
		// Parse variant key: EnumType.Member, just Member, or boolean literal (true/false)
		// Boolean literals are accepted for match-type unions over `boolean` discriminants.
		const tok = current(state);
		const isBoolLit = tok.kind == TokenKind.True || tok.kind == TokenKind.False;
		if (!isBoolLit && !isIdentLike(tok)) {
			return Result.err(`Expected variant key at line ${tok.line}`);
		}
		let key = isBoolLit ? (tok.kind == TokenKind.True ? "true" : "false") : tok.value;
		advance(state); // consume first ident
		// Handle dotted names like NodeKind.NumLit
		while (!isAtEnd(state) && current(state).kind == TokenKind.Dot) {
			advance(state); // consume '.'
			key = `${key}.${current(state).value}`;
			advance(state); // consume member name
		}
		variantKeys.push(key);

		if (current(state).kind != TokenKind.Arrow) {
			return Result.err(`Expected '=>' after variant key at line ${current(state).line}`);
		}
		advance(state); // consume '=>'

		// Parse variant type: { fields } or a type name
		const vtStart = state.position;
		skipTypeAnnotation(state);
		const vtEnd = state.position;
		const variantType = collectTokenText(state, vtStart, vtEnd);
		variantTypes.push(variantType);

		// Optional comma separator
		if (current(state).kind == TokenKind.Comma) {
			advance(state);
		}
	}

	if (current(state).kind != TokenKind.RBrace) {
		return Result.err(`Expected '}' to end variant list at line ${current(state).line}`);
	}
	advance(state); // consume '}'

	consumeSemicolon(state);

	// Build aliasType as regular union text for backward compatibility
	let aliasType = "";
	for (let i = 0; i < variantTypes.length; i += 1) {
		if (i > 0) {
			aliasType = `${aliasType} | ${variantTypes[i]}`;
		} else {
			aliasType = `| ${variantTypes[i]}`;
		}
	}

	return Result.ok(createNode(NodeKind.TypeAliasDecl, {
		aliasName,
		aliasType,
		aliasIsDistinct: false,
		aliasGenericParams: genericNames,
		discriminantName: discNameToken.value,
		discriminantType,
		variantKeys,
		variantTypes,
		nameLocation: makeLocFromToken(aliasNameToken),
	}, typeToken));
}

// ===== Enum Declaration =====
// syntax: 'enum' ID '{' (ID ('=' expr)? ',')* '}'

export function parseEnumDecl(state: ParserState): NodeResult {
	const enumToken = current(state);

	advance(state);
	const nameToken = current(state);
	if (!isIdentLike(nameToken)) {
		return Result.err(`Expected identifier after 'enum' at line ${nameToken.line}`);
	}

	advance(state);
	if (current(state).kind != TokenKind.LBrace) {
		return Result.err(`Expected '{' after enum name at line ${current(state).line}`);
	}

	return parseEnumBody(state, nameToken, enumToken);
}

// Parse `{ A, B = 2, C = A | B }` after the enum name, from the `{`. The checker folds each
// initializer; a member without one takes the previous value plus one.
function parseEnumBody(state: ParserState, nameToken: Token, anchor: Token): NodeResult {
	advance(state);
	const members: string[] = [];
	const memberLocs: SourceLocation[] = [];
	const values: number[] = [];
	const inits: Node[] = [];
	let nextValue: number = 0;
	while (!isAtEnd(state) && current(state).kind != TokenKind.RBrace) {
		const member = current(state);
		if (!isPropertyName(member)) {
			return Result.err(`Expected enum member name at line ${member.line}`);
		}

		members.push(member.value);
		memberLocs.push(makeLocFromToken(member));
		advance(state);
		let init = null as unknown as Node;
		if (!isAtEnd(state) && current(state).kind == TokenKind.Assign) {
			advance(state);
			init = try callExprParser(state);
			nextValue = literalEnumValue(init, nextValue);
		}
		inits.push(init);
		values.push(nextValue);
		nextValue = nextValue + 1;

		if (current(state).kind == TokenKind.Comma) {
			advance(state);
		}
	}

	if (current(state).kind != TokenKind.RBrace) {
		return Result.err(`Expected '}' after enum members at line ${current(state).line}`);
	}

	advance(state);
	return Result.ok(createNode(NodeKind.EnumDecl, {
		enumName: nameToken.value,
		enumMembers: members,
		enumValues: values,
		nameLocation: makeLocFromToken(nameToken),
		memberLocations: memberLocs,
		enumInits: inits,
	}, anchor));
}

function literalEnumValue(init: Node, fallback: number): number {
	if (init.kind == NodeKind.NumberLiteral) return (init.data as NumberLiteralData).value;
	if (init.kind != NodeKind.UnaryExpr) return fallback;
	const u = init.data as UnaryExprData;
	if (u.unaryOp != "-" || u.operand.kind != NodeKind.NumberLiteral) return fallback;
	return -(u.operand.data as NumberLiteralData).value;
}

// ===== Interface Declaration =====
// syntax: 'interface' ID ('<' params '>')? ('extends' type)? '{' members '}'

// Parse interface body: { field: Type; ... } — shared by parseInterfaceDecl and extern interface.
function parseInterfaceBody(state: ParserState, name: string, token: Token, genericNames: string, nodeKind: NodeKind, nameLoc: SourceLocation = null as unknown as SourceLocation): NodeResult {
	const keyword = nodeKind == NodeKind.StructDecl ? "struct" : "interface";

	// Optional extends: interface X extends Y, Z { ... }
	// Capture each parent type expression (e.g. "Y", "Container<int>", "A<T>")
	// as a raw string. Comma-separated at top level; `<>` nesting tracked.
	const extendsList: string[] = [];
	if (!isAtEnd(state) && current(state).kind == TokenKind.Extends) {
		advance(state);
		while (!isAtEnd(state) && current(state).kind != TokenKind.LBrace) {
			const parentStart = state.position;
			let depth = 0;
			while (!isAtEnd(state)) {
				const tk = current(state).kind;
				if (depth == 0 && (tk == TokenKind.Comma || tk == TokenKind.LBrace)) break;
				if (tk == TokenKind.Lt) depth = depth + 1;
				else if (tk == TokenKind.Gt) depth = depth - 1;
				advance(state);
			}
			const parentExpr = collectTokenText(state, parentStart, state.position).trim();
			if (parentExpr != "") extendsList.push(parentExpr);
			if (!isAtEnd(state) && current(state).kind == TokenKind.Comma) advance(state);
		}
	}

	if (current(state).kind != TokenKind.LBrace) {
		return Result.err(`Expected '{' after ${keyword} name at line ${current(state).line}`);
	}

	advance(state);
	const fields: string[] = [];
	const fieldTypes: string[] = [];
	const fieldTypeExprs: Node[] = [];
	const fieldLocations: SourceLocation[] = [];
	const fieldVisibility: string[] = [];
	const fieldDecorators: Node[][] = [];
	const optionalFields: string[] = [];
	const methodNames: string[] = [];
	while (!isAtEnd(state) && current(state).kind != TokenKind.RBrace) {
		if (nodeKind == NodeKind.StructDecl && (current(state).kind == TokenKind.Get || current(state).kind == TokenKind.Set)
				&& isIdentLike(peek(state, 1)) && peek(state, 2).kind == TokenKind.LParen) {
			state.trailingDecls.push(try parseStructAccessor(state, name, genericNames));
			continue;
		}
		const decoratorToken = current(state);
		const decorators: Node[] = [];
		while (!isAtEnd(state) && current(state).kind == TokenKind.At) {
			const dec = try parseMacroInvocation(state);
			if (dec.kind != NodeKind.MacroInvocation) {
				return Result.err(`Expected '@name' or '@name(args)' before a ${keyword} field at line ${dec.location.line}`);
			}
			decorators.push(dec);
		}
		if (decorators.length > 0 && nodeKind == NodeKind.StructDecl && (current(state).kind == TokenKind.Get || current(state).kind == TokenKind.Set)
				&& isIdentLike(peek(state, 1)) && peek(state, 2).kind == TokenKind.LParen) {
			const getter = try parseStructAccessor(state, name, genericNames);
			state.trailingDecls.push(finishNode(state, createNode(NodeKind.DecoratedDecl, { decorators, decoratedNode: getter }, decoratorToken)));
			continue;
		}
		let visibility = "";
		const modifier = current(state);
		if ((modifier.kind == TokenKind.Private || modifier.kind == TokenKind.Public || modifier.kind == TokenKind.Protected)
				&& isDeclaredMemberName(peek(state, 1))) {
			if (modifier.kind != TokenKind.Private || nodeKind != NodeKind.StructDecl) {
				return Result.err(`'${modifier.value}' cannot modify a field of ${keyword} at line ${modifier.line}: a ${keyword} field is visible wherever its type is${nodeKind == NodeKind.StructDecl ? ", unless it is marked 'private'" : ""}`);
			}
			visibility = "private";
			advance(state);
		}
		if (current(state).kind == TokenKind.Readonly && isDeclaredMemberName(peek(state, 1))) {
			visibility = visibility == "" ? "readonly" : `${visibility} readonly`;
			advance(state);
		}
		const field = current(state);
		if (!isDeclaredMemberName(field)) {
			return Result.err(`Expected field name in ${keyword} at line ${field.line}`);
		}
		if (field.kind == TokenKind.Function && isIdentLike(peek(state, 1)) && peek(state, 2).kind == TokenKind.LParen) {
			return Result.err(`'function ${peek(state, 1).value}(...)' does not belong in ${keyword} at line ${field.line}: write the method signature '${peek(state, 1).value}(...): T'`);
		}
		const afterName = peek(state, 1).kind == TokenKind.Question ? peek(state, 2).kind : peek(state, 1).kind;
		const isMethodSignature = afterName == TokenKind.LParen || afterName == TokenKind.Lt;
		if (isMethodSignature) {
			if (nodeKind == NodeKind.StructDecl) {
				return Result.err(`'${field.value}(...)' is a method signature, which a struct cannot declare at line ${field.line}: a struct method is an extension function 'function ${field.value}(this s: S)'`);
			}
			if (afterName == TokenKind.Lt) {
				return Result.err(`Generic method signature '${field.value}<...>(...)' in interface at line ${field.line}: not supported yet, write the member as a property of a generic function type`);
			}
			if (methodNames.includes(field.value)) {
				return Result.err(`Overloaded method signature '${field.value}' in interface at line ${field.line}: an interface member has one type, so declare '${field.value}' once`);
			}
			if (fields.includes(field.value)) {
				return Result.err(`Method signature '${field.value}' in interface at line ${field.line} collides with the property of the same name: declare '${field.value}' once`);
			}
			methodNames.push(field.value);
		} else if (methodNames.includes(field.value)) {
			return Result.err(`Property '${field.value}' in interface at line ${field.line} collides with the method signature of the same name: declare '${field.value}' once`);
		}
		fieldVisibility.push(visibility);
		fieldDecorators.push(decorators);

		fields.push(field.value);
		fieldLocations.push(makeLocFromToken(field));
		advance(state);
		let fieldIsOptional = false;
		if (!isAtEnd(state) && current(state).kind == TokenKind.Question) {
			if (nodeKind == NodeKind.StructDecl) {
				return Result.err(`Optional field '${field.value}?' in struct at line ${field.line}: '?' means '| null' and a struct field is a value type — write the nullable union type explicitly`);
			}
			fieldIsOptional = true;
			optionalFields.push(field.value);
			advance(state);
		}

		let fieldTypeStr = "";
		if (isMethodSignature) {
			const signatureStart = state.position;
			const signature = parseMethodSignatureType(state);
			let close = signatureStart;
			let depth = 0;
			while (close < state.position) {
				const tk = state.tokens[close].kind;
				if (tk == TokenKind.LParen) depth = depth + 1;
				else if (tk == TokenKind.RParen) depth = depth - 1;
				close = close + 1;
				if (depth == 0) break;
			}
			fieldTypeStr = `${collectTokenText(state, signatureStart, close)} => ${collectTokenText(state, close + 1, state.position)}`;
			fieldTypeExprs.push(signature);
		} else {
			fieldTypeStr = captureOptionalType(state);
			fieldTypeExprs.push(getLastTypeExpr()!);
		}
		fieldTypes.push(fieldIsOptional ? optionalizeTypeString(fieldTypeStr) : fieldTypeStr);

		if (!isAtEnd(state) && (current(state).kind == TokenKind.Semicolon || current(state).kind == TokenKind.Comma)) {
			advance(state);
		}
	}

	if (current(state).kind != TokenKind.RBrace) {
		return Result.err(`Expected '}' after ${keyword} body at line ${current(state).line}`);
	}

	advance(state);

	const ifaceNode = createNode(nodeKind, {
		interfaceName: name,
		interfaceFields: fields,
		interfaceFieldTypes: fieldTypes,
		interfaceExtends: extendsList,
		// nameLoc (from nameToken) is preferred; fall back to keyword token for legacy callers.
		nameLocation: nameLoc != null ? nameLoc : makeLocFromToken(token),
		interfaceFieldVisibility: fieldVisibility,
		interfaceFieldDecorators: fieldDecorators,
		interfaceOptionalFields: optionalFields,
		nativeName: "",
	}, token);
	ifaceNode.typeArg = genericNames;
	ifaceNode.typeExprs = fieldTypeExprs;
	// Repurpose paramLocations for per-field name source locations (used by resolvePass
	// to emit correct symRecords for LSP documentHighlight/goto-def).
	ifaceNode.paramLocations = fieldLocations;
	return Result.ok(ifaceNode);
}

function parseStructLikeDecl(state: ParserState, keyword: string, nodeKind: NodeKind): NodeResult {
	const token = current(state);
	advance(state);
	const nameToken = current(state);
	if (!isIdentLike(nameToken)) {
		return Result.err(`Expected identifier after '${keyword}' at line ${nameToken.line}`);
	}
	const nameLoc = makeLocFromToken(nameToken);
	advance(state);

	const generics = captureDeclarationTypeParams(state);
	const genericNames = generics.names;

	// Alias form: `struct X = TypeExpr;` or `struct X = A & B;` — composes
	// fields from the RHS type expressions. Body is implicit empty; parent
	// list captured into interfaceExtends. See LANG.md §4.6.
	// Brace depth tracked so anonymous object operands `{ role: string; }` —
	// which contain semicolons — don't terminate the RHS prematurely.
	if (!isAtEnd(state) && current(state).kind == TokenKind.Assign) {
		advance(state);
		if (nodeKind == NodeKind.StructDecl && current(state).kind == TokenKind.Match) {
			const decl = try parseDiscriminatedUnionDecl(state, nameToken.value, genericNames, token, nameToken);
			decl.genericDefaults = generics.defaults;
			decl.flags = decl.flags.incl(NodeFlag.ValueUnion);
			return Result.ok(decl);
		}
		const rhsStart = state.position;
		let braceDepth = 0;
		while (!isAtEnd(state)) {
			const tk = current(state).kind;
			if (tk == TokenKind.LBrace) braceDepth = braceDepth + 1;
			else if (tk == TokenKind.RBrace) braceDepth = braceDepth - 1;
			else if (tk == TokenKind.Semicolon && braceDepth == 0) break;
			advance(state);
		}
		const rhsExpr = collectTokenText(state, rhsStart, state.position).trim();
		if (!isAtEnd(state) && current(state).kind == TokenKind.Semicolon) advance(state);
		const parts = splitTopLevel(rhsExpr, "&");
		const aliasExtends: string[] = [];
		for (const p of parts) {
			const tp = p.trim();
			if (tp != "") aliasExtends.push(tp);
		}
		const aliasNode = createNode(nodeKind, {
			interfaceName: nameToken.value,
			interfaceFields: [],
			interfaceFieldTypes: [],
			interfaceExtends: aliasExtends,
			nameLocation: nameLoc,
			interfaceFieldVisibility: [],
			interfaceFieldDecorators: [],
			interfaceOptionalFields: [],
			nativeName: "",
		}, token);
		aliasNode.genericDefaults = generics.defaults;
		aliasNode.typeArg = genericNames;
		aliasNode.typeExprs = [];
		aliasNode.paramLocations = [];
		return Result.ok(aliasNode);
	}

	const decl = try parseInterfaceBody(state, nameToken.value, token, genericNames, nodeKind, nameLoc);
	decl.genericDefaults = generics.defaults;
	return Result.ok(decl);
}

export function parseInterfaceDecl(state: ParserState): NodeResult {
	return parseStructLikeDecl(state, "interface", NodeKind.InterfaceDecl);
}

export function parseStructDecl(state: ParserState): NodeResult {
	return parseStructLikeDecl(state, "struct", NodeKind.StructDecl);
}

// ===== Class Declaration =====
// syntax: ('abstract')? 'class' ID ('<' params '>')? ('extends' type)? ('implements' type (',' type)*)? '{' members '}'

export function parseClassDecl(state: ParserState): NodeResult {
	const classToken = current(state);
	const isAbstract = current(state).kind == TokenKind.Abstract;
	if (isAbstract) advance(state);
	if (current(state).kind != TokenKind.Class) {
		return Result.err(`Expected 'class' at line ${current(state).line}`);
	}
	advance(state);

	const nameToken = current(state);
	if (!isIdentLike(nameToken)) {
		return Result.err(`Expected class name at line ${nameToken.line}`);
	}
	advance(state);

	// Optional generic type parameters: class Foo<T>
	const generics = captureDeclarationTypeParams(state);
	const classGenerics = generics.names;

	// Optional extends: class Foo extends Bar / class Foo extends Bar<T>
	let extendsName = "";
	if (!isAtEnd(state) && current(state).kind == TokenKind.Extends) {
		advance(state);
		const extStart = state.position;
		if (isIdentLike(current(state))) {
			advance(state);
			// Capture generic args via depth-tracked skip — preserved in extendsName.
			if (!isAtEnd(state) && current(state).kind == TokenKind.Lt) {
				let depth = 1;
				advance(state);
				while (!isAtEnd(state) && depth > 0) {
					const tk = current(state).kind;
					if (tk == TokenKind.Lt) depth = depth + 1;
					else if (tk == TokenKind.Gt) depth = depth - 1;
					advance(state);
				}
			}
			extendsName = collectTokenText(state, extStart, state.position).trim();
		}
	}

	// Optional implements: class Foo implements Bar, Baz<T> — kept as written; the checker
	// resolves each entry in the class's scope.
	const implementsNames: string[] = [];
	if (!isAtEnd(state) && current(state).kind == TokenKind.Implements) {
		advance(state);
		while (!isAtEnd(state) && isIdentLike(current(state))) {
			const start = state.position;
			advance(state);
			while (!isAtEnd(state) && current(state).kind == TokenKind.Dot && isIdentLike(peek(state, 1))) {
				advance(state);
				advance(state);
			}
			skipGenericParams(state);
			implementsNames.push(collectTokenText(state, start, state.position).trim());
			if (isAtEnd(state) || current(state).kind != TokenKind.Comma) break;
			advance(state);
		}
	}

	if (current(state).kind != TokenKind.LBrace) {
		return Result.err(`Expected '{' after class declaration at line ${current(state).line}`);
	}
	advance(state);

	const members: Node[] = [];
	while (!isAtEnd(state) && current(state).kind != TokenKind.RBrace) {
		if (current(state).kind == TokenKind.Semicolon) {
			advance(state);
			continue;
		}
		const member = try parseClassMember(state);
		finishNode(state, member);
		members.push(member);
	}

	if (current(state).kind == TokenKind.RBrace) {
		advance(state);
	}

	const classNode = createNode(NodeKind.ClassDecl, {
		className: nameToken.value,
		classDisplayName: nameToken.value,
		classExtends: extendsName,
		classBody: members,
		nameLocation: makeLocFromToken(nameToken),
		classImplements: implementsNames,
	}, classToken);
	classNode.typeArg = classGenerics;
	classNode.genericDefaults = generics.defaults;
	if (isAbstract) classNode.flags = classNode.flags.incl(NodeFlag.Abstract);
	return Result.ok(classNode);
}

// ===== Actor Declaration =====
// syntax: 'actor' ID ('<' params '>')? '{' members '}'

export function parseActorDecl(state: ParserState): NodeResult {
	const actorToken = current(state);
	if (current(state).kind != TokenKind.Actor) {
		return Result.err(`Expected 'actor' at line ${current(state).line}`);
	}
	advance(state);

	const nameToken = current(state);
	if (!isIdentLike(nameToken)) {
		return Result.err(`Expected actor name at line ${nameToken.line}`);
	}
	advance(state);

	// Optional generic type parameters: actor Foo<T>
	let actorGenerics = "";
	if (!isAtEnd(state) && current(state).kind == TokenKind.Lt) {
		actorGenerics = captureGenericParams(state);
	}

	if (current(state).kind != TokenKind.LBrace) {
		return Result.err(`Expected '{' after actor declaration at line ${current(state).line}`);
	}
	advance(state);

	const members: Node[] = [];
	while (!isAtEnd(state) && current(state).kind != TokenKind.RBrace) {
		if (current(state).kind == TokenKind.Semicolon) {
			advance(state);
			continue;
		}
		const member = try parseClassMember(state);
		finishNode(state, member);
		const refusal = autoAccessorRefusal(member, "an actor");
		if (refusal != "") return Result.err(refusal);
		members.push(member);
	}

	if (current(state).kind == TokenKind.RBrace) {
		advance(state);
	}

	const actorNode = createNode(NodeKind.ActorDecl, {
		actorName: nameToken.value,
		actorBody: members,
		nameLocation: makeLocFromToken(nameToken),
	}, actorToken);
	actorNode.typeArg = actorGenerics;
	return Result.ok(actorNode);
}

function classModifierAhead(state: ParserState): boolean {
	const modifier = current(state);
	const next = peek(state, 1);
	return (modifier.kind == TokenKind.Static || next.line == modifier.line) &&
		(isPropertyName(next) || next.kind == TokenKind.Star ||
			next.kind == TokenKind.LBrace || next.kind == TokenKind.LBracket ||
			next.kind == TokenKind.String || next.kind == TokenKind.Number);
}

function parseClassMember(state: ParserState, isExtern: boolean = false): NodeResult {
	const memberToken = current(state);

	// Decorator before class member: @name(...) member
	if (current(state).kind == TokenKind.At) {
		const decorators: Node[] = [];
		while (!isAtEnd(state) && current(state).kind == TokenKind.At) {
			const dec = try parseMacroInvocation(state);
			decorators.push(dec);
		}
		const member = try parseClassMember(state, isExtern);
		return Result.ok(createNode(NodeKind.DecoratedDecl, {
			decorators,
			decoratedNode: finishOnce(state, member),
		}, memberToken));
	}

	// Capture access modifiers: public, private, protected
	let memberVisibility = "";
	if (current(state).kind == TokenKind.Public && classModifierAhead(state)) {
		memberVisibility = "public";
		advance(state);
	} else if (current(state).kind == TokenKind.Private && classModifierAhead(state)) {
		memberVisibility = "private";
		advance(state);
	} else if (current(state).kind == TokenKind.Protected && classModifierAhead(state)) {
		memberVisibility = "protected";
		advance(state);
	}

	// Check for static
	let memberIsStatic = false;
	if (current(state).kind == TokenKind.Static && classModifierAhead(state)) {
		memberIsStatic = true;
		advance(state);
	}

	if (memberIsStatic && current(state).kind == TokenKind.LBrace) {
		return callBlockParser(state);
	}

	// Check for readonly
	let memberIsReadonly = false;
	if (current(state).kind == TokenKind.Readonly && classModifierAhead(state)) {
		memberIsReadonly = true;
		advance(state);
	}

	const memberIsAbstract = current(state).kind == TokenKind.Abstract &&
		classModifierAhead(state);
	if (memberIsAbstract) advance(state);

	const modifier = current(state);
	const afterModifier = peek(state, 1);
	const memberIsOverride = modifier.kind == TokenKind.Ident && modifier.value == "override"
		&& afterModifier.line == modifier.line
		&& (isPropertyName(afterModifier) || afterModifier.kind == TokenKind.Star);
	if (memberIsOverride) advance(state);

	const accessorToken = current(state);
	const autoAccessor = accessorToken.kind == TokenKind.Ident && accessorToken.value == "accessor"
		&& isPropertyName(peek(state, 1)) && peek(state, 1).line == accessorToken.line;
	if (autoAccessor) {
		const accName = peek(state, 1).value;
		if (memberIsStatic) return Result.err(`Accessor field '${accName}' at line ${accessorToken.line} cannot be static: an accessor is a plain instance getter or setter`);
		if (memberIsReadonly) return Result.err(`Accessor field '${accName}' at line ${accessorToken.line}: 'accessor' modifier cannot be used with 'readonly' modifier`);
		advance(state);
	}

	// Check for extern modifier on methods
	let memberFlags = "";
	const memberIsExtern = current(state).kind == TokenKind.Extern && classModifierAhead(state);
	if (memberIsExtern) {
		memberFlags = "extern";
		advance(state);
	}

	// Check for async modifier on methods
	if (current(state).kind == TokenKind.Async && classModifierAhead(state)) {
		if (memberFlags != "") { memberFlags = `${memberFlags}_async`; }
		else { memberFlags = "async"; }
		advance(state);
	}

	// Check for generator star on methods
	if (current(state).kind == TokenKind.Star) {
		if (memberFlags == "async") { memberFlags = "async_generator"; }
		else { memberFlags = "generator"; }
		advance(state);
	}

	if (memberIsOverride) memberFlags = memberFlags == "" ? "override" : memberFlags + "|override";

	// Constructor — early return, own scope for try
	if (current(state).kind == TokenKind.Constructor) {
		if (memberIsOverride) {
			return Result.err(
				`A constructor cannot have an 'override' modifier at line ${modifier.line}`,
			);
		}
		const ctor = try parseClassConstructor(
			state, memberVisibility, isExtern || memberIsExtern,
		);
		if (memberIsAbstract) ctor.flags = ctor.flags.incl(NodeFlag.Abstract);
		return Result.ok(ctor);
	}

	// Get/Set accessors — early return
	// Lookahead must use peek() to skip comments, not raw state.tokens[pos+1]
	if ((current(state).kind == TokenKind.Get || current(state).kind == TokenKind.Set) &&
		isIdentLike(peek(state, 1))) {
		return parseClassAccessor(state, memberIsStatic, memberFlags, memberVisibility);
	}

	// Regular member: name followed by ( for method, or : / = / ; for property
	let nameToken = current(state);
	if (namesIteratorSymbol(state)) {
		nameToken = iteratorProtocolName(state);
		for (let skip = 0; skip < 4; skip++) advance(state);
	}
	if (!isDeclaredMemberName(nameToken)) {
		return Result.err(`Expected member name in class at line ${nameToken.line}`);
	}
	advance(state);

	let memberIsOptional = false;
	if (!isAtEnd(state) && current(state).kind == TokenKind.Question) {
		memberIsOptional = true;
		advance(state);
	}
	if (!isAtEnd(state) && current(state).kind == TokenKind.Bang && peek(state, 1).kind == TokenKind.Colon) {
		return Result.err(`Field '${nameToken.value}!' at line ${nameToken.line}: a definite-assignment '!' is refused, because a field nothing assigns has no value to read — initialize it, assign it on every path of the constructor, or declare it optional with '?'`);
	}

	// Method — early return (LParen for regular, Lt for generic like parse<T>(...))
	if (!isAtEnd(state) && (current(state).kind == TokenKind.LParen || current(state).kind == TokenKind.Lt)) {
		if (autoAccessor) {
			return Result.err(`Accessor field '${nameToken.value}' at line ${nameToken.line} cannot be a method: write 'accessor ${nameToken.value}: T' or a 'get' / 'set' pair`);
		}
		if (memberIsOptional) {
			return Result.err(`Optional method '${nameToken.value}?' at line ${nameToken.line}: declare a property with a nullable function type instead`);
		}
		const method = try parseClassMethodBody(state, nameToken, memberIsStatic, memberFlags, memberVisibility, memberIsAbstract || isExtern || memberIsExtern);
		if (memberIsAbstract) method.flags = method.flags.incl(NodeFlag.Abstract);
		return Result.ok(method);
	}

	if (memberIsOverride) {
		return Result.err(
			`Property '${nameToken.value}' at line ${nameToken.line}: ` +
			"'override' is only supported on methods",
		);
	}

	// Property — capture type and optional initializer
	const propTypeRaw = captureOptionalType(state);
	if (autoAccessor && propTypeRaw == "") {
		return Result.err(`Accessor field '${nameToken.value}' at line ${nameToken.line} needs a type annotation: write 'accessor ${nameToken.value}: T', the type its getter returns and its setter takes`);
	}
	const propType = memberIsOptional ? optionalizeTypeString(propTypeRaw) : propTypeRaw;
	const propTypeExpr = getLastTypeExpr();
	let propInit: Node = null as unknown as Node;
	if (!isAtEnd(state) && current(state).kind == TokenKind.Assign) {
		advance(state);
		propInit = try callExprParser(state);
	}
	consumeSemicolon(state);

	const propNode = createNode(NodeKind.PropertyDecl, {
		propName: nameToken.value,
		propType,
		propIsStatic: memberIsStatic,
		propIsReadonly: memberIsReadonly,
		propVisibility: memberVisibility,
		propInitializer: propInit,
	}, nameToken);
	propNode.typeExpr = propTypeExpr;
	if (autoAccessor) propNode.flags = propNode.flags.incl(NodeFlag.AutoAccessor);
	if (memberIsOptional) propNode.flags = propNode.flags.incl(NodeFlag.Optional);
	if (memberIsAbstract) propNode.flags = propNode.flags.incl(NodeFlag.Abstract);
	return Result.ok(propNode);
}

// parseParamList and skipDefaultValue imported from ../util


function parseClassConstructor(
	state: ParserState, visibility: string, isExtern: boolean,
): NodeResult {
	const ctorToken = current(state);
	advance(state);
	const raw = parseParamList(state, "constructor", true);
	const ctorParamTypeExprs = getLastParamTypeExprs();
	const ctorParamLocs = getLastParamLocations();
	const ctorPatterns = getLastParamPatterns();
	const ctorDefaults = getLastParsedDefaults();
	const ctorParams = extractParamNames(raw);
	const ctorParamTypes = extractParamTypes(raw);
	const ctorParamProps = getLastParamProps();
	while (ctorParamProps.length < ctorParams.length) ctorParamProps.push(null as unknown as Node);
	for (let i = 0; i < ctorParams.length; i += 1) {
		const prop = ctorParamProps[i];
		if (prop == null) continue;
		const pd = prop.data as PropertyDeclData;
		pd.propName = ctorParams[i];
		pd.propType = ctorParamTypes[i];
		prop.location = ctorParamLocs[i];
	}
	const signature = current(state).kind == TokenKind.Semicolon;
	if (signature && isExtern) {
		return Result.err(
			"Constructor signatures in an extern class are not supported " +
			`at line ${ctorToken.line}`,
		);
	}
	if (signature && ctorParamProps.some((prop: Node): boolean => prop != null)) {
		return Result.err(
			"A parameter property is only allowed in a constructor implementation " +
			`at line ${ctorToken.line}`,
		);
	}
	if (signature) consumeSemicolon(state);
	const body = signature
		? createNode(NodeKind.BlockStmt, { statements: [] }, ctorToken)
		: prependParamPatterns(
			try callBlockParser(state), ctorPatterns, ctorParamLocs,
		);
	const ctorNode = createNode(NodeKind.ConstructorDecl, {
		ctorParams,
		ctorParamTypes,
		ctorBody: body,
		ctorDefaults,
		ctorVisibility: visibility,
		ctorParamProps,
		ctorFlags: signature ? "overload" : "",
	}, ctorToken);
	ctorNode.typeExprs = ctorParamTypeExprs;
	ctorNode.paramLocations = ctorParamLocs;
	return Result.ok(ctorNode);
}

function autoAccessorRefusal(member: Node, owner: string): string {
	const field = member.kind == NodeKind.DecoratedDecl ? (member.data as DecoratedDeclData).decoratedNode : member;
	if (field == null || field.kind != NodeKind.PropertyDecl || !field.flags.has(NodeFlag.AutoAccessor)) return "";
	return `Accessor field '${(field.data as PropertyDeclData).propName}' at line ${field.location.line}: an accessor field belongs to a class, not to ${owner}`;
}

function parseClassAccessor(state: ParserState, isStatic: boolean, flags: string, visibility: string): NodeResult {
	const accToken = current(state);
	const accKind = current(state).value;
	advance(state);
	const accNameToken = current(state);
	const accName = accNameToken.value;
	advance(state);
	const raw = parseParamList(state, `${accKind}_${accName}`);
	const accParamTypeExprs = getLastParamTypeExprs();
	const accParamLocs = getLastParamLocations();
	const accPatterns = getLastParamPatterns();
	const accDefaults = getLastParsedDefaults();
	const methodParams = extractParamNames(raw);
	const methodParamTypes = extractParamTypes(raw);
	const arityError = accessorArityError(accKind, accName, methodParams.length, accNameToken.line);
	if (arityError != "") return Result.err(arityError);
	if (isStatic || flags != "") {
		return Result.err(`Accessor '${accKind} ${accName}' at line ${accNameToken.line} cannot be ${isStatic ? "static" : flags}: an accessor is a plain instance getter or setter`);
	}
	const methodReturnType = captureOptionalType(state);
	const methodReturnTypeExpr = getLastTypeExpr();
	const body = prependParamPatterns(try callBlockParser(state), accPatterns, accParamLocs);
	const accNode = createNode(NodeKind.MethodDecl, {
		methodName: `${accKind}_${accName}`,
		methodParams,
		methodParamTypes,
		methodBody: body,
		methodIsStatic: isStatic,
		nameLocation: makeLocFromToken(accNameToken),
		methodFlags: flags,
		methodVisibility: visibility,
		methodReturnType,
		methodDefaults: accDefaults,
		nativeName: "",
	}, accToken);
	accNode.typeExpr = methodReturnTypeExpr;
	accNode.typeExprs = accParamTypeExprs;
	accNode.paramLocations = accParamLocs;
	accNode.flags = accNode.flags.incl(NodeFlag.Accessor);
	return Result.ok(accNode);
}

function accessorArityError(accKind: string, accName: string, paramCount: int32, line: int32): string {
	if (accKind == "get" && paramCount != 0) return `Getter '${accName}' at line ${line} cannot take parameters`;
	if (accKind == "set" && paramCount != 1) return `Setter '${accName}' at line ${line} must take exactly one parameter`;
	return "";
}

function parseStructAccessor(state: ParserState, structName: string, genericNames: string): NodeResult {
	const accToken = current(state);
	const accNameToken = peek(state, 1);
	if (accToken.kind == TokenKind.Set) {
		return Result.err(`Setter '${accNameToken.value}' in struct '${structName}' at line ${accToken.line}: a struct takes getters only — assign its fields`);
	}
	if (genericNames != "") {
		return Result.err(`Getter '${accNameToken.value}' in generic struct '${structName}' at line ${accToken.line} is not supported`);
	}
	advance(state);
	advance(state);
	const raw = parseParamList(state, `get_${accNameToken.value}`);
	const arityError = accessorArityError("get", accNameToken.value, extractParamNames(raw).length, accNameToken.line);
	if (arityError != "") return Result.err(arityError);
	const fnReturnType = captureOptionalType(state);
	const fnReturnTypeExpr = getLastTypeExpr();
	const fnBody = try callBlockParser(state);
	const nameLoc = makeLocFromToken(accNameToken);
	const fnNode = finishNode(state, createNode(NodeKind.FunctionDecl, {
		fnName: `get_${accNameToken.value}`,
		params: ["this"],
		fnParamTypes: [structName],
		fnBody,
		fnFlags: `ext:this:${structName}`,
		fnReturnType,
		fnDefaults: [null as unknown as Node],
		nativeName: "",
		nameLocation: nameLoc,
	}, accToken));
	fnNode.typeExpr = fnReturnTypeExpr;
	fnNode.typeExprs = [null as unknown as Node];
	fnNode.paramLocations = [nameLoc];
	fnNode.flags = fnNode.flags.incl(NodeFlag.Accessor);
	return Result.ok(fnNode);
}

function writtenDefaults(defaults: (Node | null)[]): (Node | null)[] | null {
	return defaults.some((d: Node | null): boolean => d != null) ? defaults : null;
}

function namesIteratorSymbol(state: ParserState): boolean {
	return current(state).kind == TokenKind.LBracket
		&& peek(state, 1).kind == TokenKind.Ident && peek(state, 1).value == "Symbol"
		&& peek(state, 2).kind == TokenKind.Dot
		&& peek(state, 3).kind == TokenKind.Ident && (peek(state, 3).value == "iterator" || peek(state, 3).value == "asyncIterator")
		&& peek(state, 4).kind == TokenKind.RBracket;
}

function iteratorProtocolName(state: ParserState): Token {
	const open = current(state);
	const name = createToken(TokenKind.Ident, peek(state, 3).value == "asyncIterator" ? "toItemsAsync" : "toItems", open.line);
	name.column = open.column;
	name.endLine = open.endLine;
	name.endColumn = open.endColumn;
	return name;
}

function parseClassMethodBody(state: ParserState, nameToken: Token, isStatic: boolean, flags: string, visibility: string, isAbstractOrExtern: boolean): NodeResult {
	// Capture optional generic params: method<T>(...) — same as regular function parser
	const generics = captureDeclarationTypeParams(state);
	const genericNames = generics.names;
	if (genericNames != "") {
		if (flags == "") { flags = `gen:${genericNames}`; }
		else { flags = `${flags}|gen:${genericNames}`; }
	}
	const raw = parseParamList(state, nameToken.value);
	const methodParamTypeExprs = getLastParamTypeExprs();
	const methodParamLocs = getLastParamLocations();
	const methodPatterns = getLastParamPatterns();
	const methodDefaults = getLastParsedDefaults();
	const methodParams = extractParamNames(raw);
	const methodParamTypes = extractParamTypes(raw);
	// Optional return type
	const methodReturnType = captureOptionalType(state);
	const methodRetTypeExpr = getLastTypeExpr();

	// Extern methods: 'from "c_name";' instead of body
	let methodNativeName = "";
	if (!isAtEnd(state) && current(state).kind == TokenKind.From) {
		advance(state); // consume 'from'
		if (!isAtEnd(state) && current(state).kind == TokenKind.String) {
			methodNativeName = current(state).value;
			advance(state);
		}
		consumeSemicolon(state);
		const mNode1 = createNode(NodeKind.MethodDecl, {
			methodName: nameToken.value,
			methodParams,
			methodParamTypes,
			methodBody: createNode(NodeKind.BlockStmt, { statements: [] }, nameToken),
			methodIsStatic: isStatic,
			methodFlags: flags,
			methodVisibility: visibility,
			methodReturnType,
			methodDefaults,
			nativeName: methodNativeName,
			nameLocation: makeLocFromToken(nameToken),
		}, nameToken);
		mNode1.typeExpr = methodRetTypeExpr;
		mNode1.typeExprs = methodParamTypeExprs;
		mNode1.paramLocations = methodParamLocs;
		mNode1.genericDefaults = writtenDefaults(generics.defaults);
		return Result.ok(mNode1);
	}

	if (current(state).kind == TokenKind.Semicolon) {
		consumeSemicolon(state);
		if (!isAbstractOrExtern) flags = flags == "" ? "overload" : `${flags}|overload`;
		const mNode2 = createNode(NodeKind.MethodDecl, {
			methodName: nameToken.value,
			methodParams,
			methodParamTypes,
			methodBody: createNode(NodeKind.BlockStmt, { statements: [] }, nameToken),
			methodIsStatic: isStatic,
			methodFlags: flags,
			methodVisibility: visibility,
			methodReturnType,
			methodDefaults,
			nativeName: "",
			nameLocation: makeLocFromToken(nameToken),
		}, nameToken);
		mNode2.typeExpr = methodRetTypeExpr;
		mNode2.typeExprs = methodParamTypeExprs;
		mNode2.paramLocations = methodParamLocs;
		mNode2.genericDefaults = writtenDefaults(generics.defaults);
		return Result.ok(mNode2);
	}
	const body = prependParamPatterns(try callBlockParser(state), methodPatterns, methodParamLocs);
	const mNode3 = createNode(NodeKind.MethodDecl, {
		methodName: nameToken.value,
		methodParams,
		methodParamTypes,
		methodBody: body,
		methodIsStatic: isStatic,
		methodFlags: flags,
		methodVisibility: visibility,
		methodReturnType,
		methodDefaults,
		nativeName: "",
		nameLocation: makeLocFromToken(nameToken),
	}, nameToken);
	mNode3.typeExpr = methodRetTypeExpr;
	mNode3.typeExprs = methodParamTypeExprs;
	mNode3.paramLocations = methodParamLocs;
	mNode3.genericDefaults = writtenDefaults(generics.defaults);
	return Result.ok(mNode3);
}

// ===== Destructuring Patterns =====
// syntax: arrayPattern = '[' (ID | pattern | '...' ID)* ']'
// syntax: objectPattern = '{' (ID (':' (ID | pattern))? | '...' ID)* '}'

export function parseArrayPattern(state: ParserState): NodeResult {
	const bracketToken = current(state);
	advance(state); // consume '['
	const elements: Node[] = [];
	const defaults: Node[] = [];
	let hasRest = false;
	while (!isAtEnd(state) && current(state).kind != TokenKind.RBracket) {
		// Rest element: ...x
		if (current(state).kind == TokenKind.DotDotDot) {
			hasRest = true;
			const spreadToken = current(state);
			advance(state);
			const restIdent = current(state);
			if (isIdentLike(restIdent)) {
				advance(state);
				elements.push(finishNode(state, createNode(NodeKind.SpreadExpr, {
					spreadArg: finishToken(createNode(NodeKind.Identifier, { name: restIdent.value }, restIdent), restIdent),
				}, spreadToken)));
			}
		} else if (current(state).kind == TokenKind.LBracket) {
			// Nested array pattern
			const nested = try parseArrayPattern(state);
			elements.push(nested);
		} else if (current(state).kind == TokenKind.LBrace) {
			// Nested object pattern
			const nested = try parseObjectPattern(state, false);
			elements.push(nested);
		} else if (isIdentLike(current(state))) {
			const elemToken = current(state);
			advance(state);
			elements.push(finishToken(createNode(NodeKind.Identifier, { name: elemToken.value }, elemToken), elemToken));
			if (!isAtEnd(state) && current(state).kind == TokenKind.Assign) {
				advance(state);
				const dIdx = elements.length - 1;
				while (defaults.length < dIdx) { defaults.push(null as unknown as Node); }
				const dExpr = try callExprParser(state);
				defaults.push(dExpr);
			}
		} else if (current(state).kind == TokenKind.Comma) {
			// Elision: [,, x] — push a placeholder
			elements.push(createNode(NodeKind.Identifier, { name: "_" }, current(state)));
		} else {
			break;
		}
		if (current(state).kind == TokenKind.Comma) {
			advance(state);
		} else {
			break;
		}
	}
	if (current(state).kind == TokenKind.RBracket) { advance(state); }
	return Result.ok(finishNode(state, createNode(NodeKind.ArrayPattern, {
		patternElements: elements,
		hasRestElement: hasRest,
		patternDefaults: defaults,
	}, bracketToken)));
}

export function parseObjectPattern(state: ParserState, allowQuotedKeys: boolean = true): NodeResult {
	const braceToken = current(state);
	advance(state); // consume '{'
	const props: Node[] = [];
	let hasRest = false;
	while (!isAtEnd(state) && current(state).kind != TokenKind.RBrace) {
		// Rest property: ...rest
		if (current(state).kind == TokenKind.DotDotDot) {
			hasRest = true;
			const spreadToken = current(state);
			advance(state);
			const restIdent = current(state);
			if (isIdentLike(restIdent)) {
				advance(state);
				props.push(finishNode(state, createNode(NodeKind.SpreadExpr, {
					spreadArg: finishToken(createNode(NodeKind.Identifier, { name: restIdent.value }, restIdent), restIdent),
				}, spreadToken)));
			}
		} else if (isIdentLike(current(state)) || current(state).kind == TokenKind.String) {
			const keyToken = current(state);
			advance(state);
			if (keyToken.kind == TokenKind.String) {
				if (!allowQuotedKeys) return Result.err(`Quoted object binding key in a nested pattern is not supported at line ${keyToken.line}`);
				if (current(state).kind != TokenKind.Colon || !isIdentLike(peek(state, 1))) {
					return Result.err(`Quoted object binding key requires ':' and a direct identifier target at line ${keyToken.line}`);
				}
			}
			// Check for rename: { key: alias } or { key: { nested } } or { key: [nested] }
			if (!isAtEnd(state) && current(state).kind == TokenKind.Colon) {
				advance(state); // consume ':'
				if (current(state).kind == TokenKind.LBrace) {
					const nested = try parseObjectPattern(state, false);
					props.push(finishNode(state, createNode(NodeKind.ObjectPatternProp, {
						propKey: keyToken.value,
						propAlias: nested,
						propDefault: null,
					}, keyToken)));
				} else if (current(state).kind == TokenKind.LBracket) {
					const nested = try parseArrayPattern(state);
					props.push(finishNode(state, createNode(NodeKind.ObjectPatternProp, {
						propKey: keyToken.value,
						propAlias: nested,
						propDefault: null,
					}, keyToken)));
				} else if (isIdentLike(current(state))) {
					const aliasToken = current(state);
					advance(state);
					let aliasDefault: Node | null = null;
					if (!isAtEnd(state) && current(state).kind == TokenKind.Assign) {
						advance(state);
						aliasDefault = try callExprParser(state);
					}
					props.push(finishNode(state, createNode(NodeKind.ObjectPatternProp, {
						propKey: keyToken.value,
						propAlias: finishToken(createNode(NodeKind.Identifier, { name: aliasToken.value }, aliasToken), aliasToken),
						propDefault: aliasDefault,
					}, keyToken)));
				}
			} else {
				// Shorthand: { key } — alias is same as key
				let shorthandDefault: Node | null = null;
				if (!isAtEnd(state) && current(state).kind == TokenKind.Assign) {
					advance(state);
					shorthandDefault = try callExprParser(state);
				}
				props.push(finishNode(state, createNode(NodeKind.ObjectPatternProp, {
					propKey: keyToken.value,
					propAlias: finishToken(createNode(NodeKind.Identifier, { name: keyToken.value }, keyToken), keyToken),
					propDefault: shorthandDefault,
				}, keyToken)));
			}
		} else {
			break;
		}
		if (current(state).kind == TokenKind.Comma) {
			advance(state);
		} else {
			break;
		}
	}
	if (current(state).kind == TokenKind.RBrace) { advance(state); }
	return Result.ok(finishNode(state, createNode(NodeKind.ObjectPattern, {
		patternProps: props,
		hasRestProp: hasRest,
	}, braceToken)));
}

// skipDefaultValue imported from ../util

// ===== Macro Invocation (Decorator) =====
// syntax: '@' ID ('(' args ')')?

export function parseMacroInvocation(state: ParserState): NodeResult {
	const atToken = current(state);
	advance(state); // consume '@'
	const nameToken = current(state);
	// Accept identifiers and keywords as macro names (e.g., @export, @inline)
	let macroName = nameToken.value;
	advance(state);
	while (!isAtEnd(state) && current(state).kind == TokenKind.Dot) {
		advance(state);
		macroName = macroName + "." + current(state).value;
		advance(state);
	}

	// @comptime { ... } — produce ComptimeBlock instead of MacroInvocation
	if (macroName == "comptime" && !isAtEnd(state) && current(state).kind == TokenKind.LBrace) {
		const comptimeBody = try callBlockParser(state);
		return Result.ok(finishNode(state, createNode(NodeKind.ComptimeBlock, { comptimeBody }, atToken)));
	}

	// Optional arguments: @name(arg1, arg2)
	const args: Node[] = [];
	let hasParens = false;
	if (!isAtEnd(state) && current(state).kind == TokenKind.LParen) {
		hasParens = true;
		advance(state); // consume '('
		while (!isAtEnd(state) && current(state).kind != TokenKind.RParen) {
			const arg = try callExprParser(state);
			args.push(arg);
			if (current(state).kind == TokenKind.Comma) {
				advance(state);
			} else {
				break;
			}
		}
		if (current(state).kind == TokenKind.RParen) {
			advance(state);
		}
	}

	return Result.ok(finishNode(state, createNode(NodeKind.MacroInvocation, {
		macroName,
		macroArgs: args,
		macroHasParens: hasParens,
	}, atToken)));
}

// ===== Extern Declaration =====
// syntax: 'extern' ('function' | 'class' | 'const' | 'var' | 'type' | 'enum' | 'interface' | 'macro') ID ...

// Returns native name or "". Caller handles its own terminator after the call.
function parseOptionalFromClause(state: ParserState): string {
	if (isAtEnd(state) || current(state).kind != TokenKind.From) return "";
	advance(state); // consume 'from'
	if (!isAtEnd(state) && current(state).kind == TokenKind.String) {
		const name = current(state).value;
		advance(state);
		return name;
	}
	return "";
}

export function parseExternDecl(state: ParserState): NodeResult {
	const externToken = current(state);
	advance(state); // consume 'extern'

	// Determine the extern kind from next keyword
	const kindToken = current(state);
	const externKind = match (kindToken.kind) {
		TokenKind.Function => ExternKind.Function,
		TokenKind.Class => ExternKind.Class,
		TokenKind.Const => ExternKind.Const,
		TokenKind.Var => ExternKind.Var,
		TokenKind.Let => ExternKind.Let,
		TokenKind.Type => ExternKind.Type,
		TokenKind.Enum => ExternKind.Enum,
		TokenKind.Interface => ExternKind.Interface,
		TokenKind.Struct => ExternKind.Struct,
		TokenKind.Macro => ExternKind.Macro,
		_ => ExternKind.Invalid,
	};
	if (externKind == ExternKind.Invalid) {
		return Result.err(`Expected declaration keyword after 'extern' at line ${kindToken.line}`);
	}
	advance(state); // consume the keyword

	// For macro: optional '@' prefix
	if (externKind == ExternKind.Macro && !isAtEnd(state) && current(state).kind == TokenKind.At) {
		advance(state);
	}

	// Parse name (includes backtick operator names like `==`, `<`, `[]`)
	const nameToken = current(state);
	if (!isIdentLike(nameToken) && !isPropertyName(nameToken) && nameToken.kind != TokenKind.OperatorIdent) {
		return Result.err(`Expected identifier in extern declaration at line ${nameToken.line}`);
	}
	advance(state);

	// Capture optional generic params: extern function sort<T>(arr: T[]): void
	const genericNames = captureGenericParams(state);

	// Extern functions → FunctionDecl with "extern" in fnFlags (Standard reference: importc pragma)
	if (externKind == ExternKind.Function) {
		const raw = parseParamList(state, nameToken.value);
		const externParamTypeExprs = getLastParamTypeExprs();
		const externParamLocs = getLastParamLocations();
		const externDefaults = getLastParsedDefaults();
		const params = extractParamNames(raw);
		const fnParamTypes = extractParamTypes(raw);

		// Detect extension methods (this/typeof) — same logic as regular functions
		let flags = applyExtensionFlags("extern", params, fnParamTypes, genericNames);

		const fnReturnType = captureOptionalType(state);
		const externRetTypeExpr = getLastTypeExpr();

		// Parse optional 'from "c_name"' clause or body/semicolon
		let fnBody: Node = createNode(NodeKind.BlockStmt, { statements: [] as Node[] }, externToken);
		let nativeName = parseOptionalFromClause(state);
		if (nativeName != "" || (isAtEnd(state) || current(state).kind != TokenKind.LBrace)) {
			consumeSemicolon(state);
		} else {
			fnBody = try callBlockParser(state);
		}

		// Static extensions strip the synthetic typeof param (not a runtime param)
		const isStatic = params.length > 0 && params[0].length > 7 && params[0].slice(0, 7) == "typeof:";

		const externFnNode = createNode(NodeKind.FunctionDecl, {
			fnName: nameToken.value,
			params: isStatic ? stripFirstParam(params) : params,
			fnParamTypes: isStatic ? stripFirstParam(fnParamTypes) : fnParamTypes,
			fnBody,
			fnFlags: flags,
			fnReturnType,
			fnDefaults: isStatic ? stripFirstDefault(externDefaults) : externDefaults,
			nativeName,
			nameLocation: makeLocFromToken(nameToken),
		}, externToken);
		externFnNode.typeExpr = externRetTypeExpr;
		externFnNode.typeExprs = externParamTypeExprs;
		externFnNode.paramLocations = isStatic ? stripFirstLoc(externParamLocs) : externParamLocs;
		return Result.ok(externFnNode);
	}

	// Extern enum with body: parse as EnumDecl with ExternC flag.
	if (externKind == ExternKind.Enum && !isAtEnd(state) && current(state).kind == TokenKind.LBrace) {
		const enumNode = try parseEnumBody(state, nameToken, externToken);
		enumNode.flags = enumNode.flags.incl(NodeFlag.ExternC);
		return Result.ok(enumNode);
	}

	// Extern interface with field body: parse as InterfaceDecl with ExternC flag.
	// Reuses the full interface resolution pipeline (fields, types, generics).
	// Only applies when body contains fields (name: Type), not methods (name(): Type).
	const structNativeName = externKind == ExternKind.Struct ? parseOptionalFromClause(state) : "";
	if (structNativeName != "" && (isAtEnd(state) || current(state).kind != TokenKind.LBrace)) {
		consumeSemicolon(state);
		return Result.ok(createNode(NodeKind.ExternDecl, {
			externKind,
			externName: nameToken.value,
			nativeName: structNativeName,
			externType: "",
		}, externToken));
	}
	if ((externKind == ExternKind.Interface || externKind == ExternKind.Struct) && !isAtEnd(state) && current(state).kind == TokenKind.LBrace) {
		const bodyNodeKind = externKind == ExternKind.Struct ? NodeKind.StructDecl : NodeKind.InterfaceDecl;
		// Peek ahead to determine if body has fields or methods
		const savedPos = state.position;
		let hasFieldBody = true;
		advance(state); // skip {
		if (!isAtEnd(state) && current(state).kind != TokenKind.RBrace) {
			// Check second token after field name: colon = field, lparen = method
			if (isPropertyName(current(state))) {
				advance(state); // skip name
				if (!isAtEnd(state) && current(state).kind == TokenKind.LParen) {
					hasFieldBody = false; // method signature, not field
				}
			}
		}
		state.position = savedPos; // rewind

		if (hasFieldBody) {
			const ifaceResult = parseInterfaceBody(state, nameToken.value, externToken, genericNames, bodyNodeKind, makeLocFromToken(nameToken));
			if (ifaceResult.ok) {
				if (!isAtEnd(state) && current(state).kind == TokenKind.From) {
					return Result.err(`extern ${kindToken.value} '${nameToken.value}': write 'from "<C name>"' before the field list, not after it, at line ${current(state).line}`);
				}
				ifaceResult.value.flags = ifaceResult.value.flags.incl(NodeFlag.ExternC);
				(ifaceResult.value.data as InterfaceDeclData).nativeName = structNativeName;
				return ifaceResult;
			}
		}
		if (structNativeName != "") {
			return Result.err(`extern struct '${nameToken.value}' from "${structNativeName}": the body must be a field list (name: Type) at line ${nameToken.line}`);
		}
	}

	// Extern class with body: parse as ClassDecl with ExternC flag.
	// Class body supports fields (name: Type) and extern methods (name(...): Type).
	// parseClassMember already handles 'extern' modifier on methods.
	if (externKind == ExternKind.Class && !isAtEnd(state)) {
		let extendsName = "";
		if (!isAtEnd(state) && current(state).kind == TokenKind.Extends) {
			advance(state);
			const extStart = state.position;
			if (isIdentLike(current(state))) advance(state);
			skipGenericParams(state);
			extendsName = collectTokenText(state, extStart, state.position).trim();
		}
		if (!isAtEnd(state) && current(state).kind == TokenKind.LBrace) {
			advance(state); // skip {
			const members: Node[] = [];
			while (!isAtEnd(state) && current(state).kind != TokenKind.RBrace) {
				if (current(state).kind == TokenKind.Semicolon) { advance(state); continue; }
				const member = finishNode(state, try parseClassMember(state, true));
				const refusal = autoAccessorRefusal(member, "an extern class");
				if (refusal != "") return Result.err(refusal);
				members.push(member);
			}
			if (!isAtEnd(state) && current(state).kind == TokenKind.RBrace) advance(state);
			const classNode = createNode(NodeKind.ClassDecl, {
				className: nameToken.value,
				classDisplayName: nameToken.value,
				classExtends: extendsName,
				classBody: members,
				nameLocation: makeLocFromToken(nameToken),
				classImplements: [],
			}, externToken);
			classNode.typeArg = genericNames;
			classNode.flags = classNode.flags.incl(NodeFlag.ExternC);
			return Result.ok(classNode);
		} else {
			// extern class FILE; — opaque type with optional `from "native"`.
			const externNativeName = parseOptionalFromClause(state);
			consumeSemicolon(state);
			const opaqueNode = createNode(NodeKind.ExternDecl, {
				externKind,
				externName: nameToken.value,
				nativeName: externNativeName,
				externType: "",
			}, externToken);
			opaqueNode.typeArg = genericNames;
			return Result.ok(opaqueNode);
		}
	}

	// Non-function externs: keep ExternDecl node
	skipBalanced(state, TokenKind.LParen, TokenKind.RParen);
	const externType = captureOptionalType(state);
	const externTypeExpr = getLastTypeExpr();

	if (!isAtEnd(state) && current(state).kind == TokenKind.Extends) {
		advance(state);
		skipTypeAnnotation(state);
	}

	// Parse optional 'from "c_name"' clause or body/semicolon
	const externNativeName = parseOptionalFromClause(state);
	if (externNativeName != "") {
		consumeSemicolon(state);
	} else if (!isAtEnd(state) && current(state).kind == TokenKind.LBrace) {
		skipBalanced(state, TokenKind.LBrace, TokenKind.RBrace);
	} else {
		consumeSemicolon(state);
	}

	const externNode = createNode(NodeKind.ExternDecl, {
		externKind,
		externName: nameToken.value,
		nativeName: externNativeName,
		externType,
	}, externToken);
	externNode.typeExpr = externTypeExpr;
	return Result.ok(externNode);
}

// ===== Macro Declaration =====
// syntax: 'macro' ID ('<' type params '>')? '(' params ')' (':' type)? block

export function parseMacroDecl(state: ParserState): NodeResult {
	const macroToken = current(state);
	advance(state); // consume 'macro'

	const nameToken = current(state);
	if (!isIdentLike(nameToken)) {
		return Result.err(`Expected identifier after 'macro' at line ${nameToken.line}`);
	}
	advance(state);

	const macroDeclTypeParams = captureGenericParams(state);
	const raw = parseParamList(state, nameToken.value);
	const macroDeclParams = extractParamNames(raw);
	const macroDeclParamTypes = extractParamTypes(raw);
	const receiver = macroDeclParams.length > 0 ? macroDeclParams[0] : "";
	if (receiver == "this" || receiver.startsWith("this:ref:") || receiver.startsWith("typeof:")) {
		return Result.err(`The first parameter of macro '${nameToken.value}' can only be written 'this name: Node' at line ${nameToken.line}`);
	}

	const macroDeclReturnType = captureOptionalType(state);
	const returnTypeExpr = getLastTypeExpr();

	const body = try callBlockParser(state);

	const node = createNode(NodeKind.MacroDecl, {
		macroDeclName: nameToken.value,
		macroDeclParams,
		macroDeclParamTypes,
		macroDeclTypeParams,
		macroDeclReturnType,
		macroDeclBody: body,
	}, macroToken);
	node.typeExpr = returnTypeExpr;
	return Result.ok(node);
}

export function parseConverterDecl(state: ParserState): NodeResult {
	const convToken = current(state);
	const start = state.position;
	advance(state); // consume 'converter'

	const nameToken = current(state);
	if (!isIdentLike(nameToken)) {
		return Result.err(`Expected identifier after 'converter' at line ${nameToken.line}`);
	}
	advance(state);

	const raw = parseParamList(state, nameToken.value);
	const params = extractParamNames(raw);
	const paramTypes = extractParamTypes(raw);
	if (params.length != 1 || paramTypes[0] != "Node") {
		state.position = start;
		return parseRuntimeConverterDecl(state);
	}

	const macroDeclReturnType = captureOptionalType(state);
	if (macroDeclReturnType == "") {
		return Result.err(`converter '${nameToken.value}' requires an explicit return type at line ${nameToken.line}`);
	}
	const returnTypeExpr = getLastTypeExpr();

	const body = try callBlockParser(state);

	const node = createNode(NodeKind.MacroDecl, {
		macroDeclName: nameToken.value,
		macroDeclParams: params,
		macroDeclParamTypes: paramTypes,
		macroDeclTypeParams: "",
		macroDeclReturnType,
		macroDeclBody: body,
	}, convToken);
	node.flags = node.flags.incl(NodeFlag.Converter);
	node.typeExpr = returnTypeExpr;
	return Result.ok(node);
}

function parseRuntimeConverterDecl(state: ParserState): NodeResult {
	const nameAt = peek(state, 1).kind == TokenKind.Star ? 2 : 1;
	const generic = peek(state, nameAt + 1).kind == TokenKind.Lt;
	const decl = try parseFunctionDecl(state);
	const fd = decl.data as FunctionDeclData;
	const where = `at line ${fd.nameLocation.line}`;
	if (generic) {
		return Result.err(`converter '${fd.fnName}' cannot be generic ${where}`);
	}
	if (fd.params.length != 1) {
		return Result.err(`converter '${fd.fnName}' must take exactly one parameter ${where}`);
	}
	if (fd.fnDefaults.length > 0 && fd.fnDefaults[0] != null) {
		return Result.err(`converter '${fd.fnName}' parameter cannot have a default value ${where}`);
	}
	if (fd.fnReturnType == "") {
		return Result.err(`converter '${fd.fnName}' requires an explicit return type ${where}`);
	}
	decl.flags = decl.flags.incl(NodeFlag.Converter);
	return Result.ok(decl);
}

// ===== Tests =====

import "./core"; // registers parser callbacks
// Variable — const vs let
test "const decl" { assert programOk("const x = 42;"); }

test "let decl" { assert programOk("let y = 0;"); }
// Function — empty, with params, with body
test "function empty" { assert programOk("function f() { }"); }

test "function multi-stmt" { assert programOk("function f() { const x = 1; return x; }"); }
// Import — distinct paths: named, aliased, side-effect
test "import named" { assert programOk("import { Token, TokenKind } from \"./token\";"); }

test "import aliased" { assert programOk("import { Token as T } from \"./token\";"); }

test "import side-effect" { assert programOk("import \"./polyfill\";"); }
// Export — distinct paths: decl, re-export, re-export aliased
test "export function" { assert programOk("export function f() { return 1; }"); }

test "export const" { assert programOk("export const x = 42;"); }

test "re-export" { assert programOk("export { Node, NodeKind } from \"./node\";"); }

test "re-export aliased" { assert programOk("export { Token as T } from \"./token\";"); }

test "import star as" { assert programOk("import * as ns from \"./lib\";"); }

test "import star as data" {
	const d = stmtAt("import * as ns from \"./lib\";", 0).data as ImportDeclData;
	assert d.importNames[0] == "*";
	assert d.importAliases[0] == "ns";
	assert d.importSource == "./lib";
}

test "import specifier keeps the alias position next to the name position" {
	const d = stmtAt("import { f as gg, h } from \"./lib\";", 0).data as ImportDeclData;
	assert d.nameLocations[0].column == 10;
	assert d.aliasLocations[0].column == 15;
	assert d.nameLocations[1].column == 19;
	assert d.aliasLocations[1].column == d.nameLocations[1].column;
}

test "import specifier alias on its own line has its own line" {
	const d = stmtAt("import {\n\tf as\n\t\tgg,\n\ti as j,\n} from \"./lib\";", 0).data as ImportDeclData;
	assert d.nameLocations[0].line == 2;
	assert d.aliasLocations[0].line == 3;
	assert d.aliasLocations[0].column == 3;
	assert d.aliasLocations[1].line == 4;
	assert d.aliasLocations[1].column == 7;
}

test "re-export specifier keeps the alias position" {
	const ex = stmtAt("export { f as gg } from \"./lib\";", 0).data as ExportDeclData;
	const imp = ex.exportedDecl.data as ImportDeclData;
	assert imp.nameLocations[0].column == 10;
	assert imp.aliasLocations[0].column == 15;
}

test "export star" { assert programOk("export * from \"./lib\";"); }

test "export star is ExportDecl" { assert stmtKind("export * from \"./lib\";") == NodeKind.ExportDecl; }

test "export star data" {
	const ex = stmtAt("export * from \"./lib\";", 0).data as ExportDeclData;
	const imp = ex.exportedDecl.data as ImportDeclData;
	assert imp.importNames[0] == "*";
	assert imp.importAliases[0] == "*";
	assert imp.importSource == "./lib";
}

test "export star as namespace data" {
	const ex = stmtAt("export * as JSX from \"./jsx\";", 0).data as ExportDeclData;
	const imp = ex.exportedDecl.data as ImportDeclData;
	assert imp.importNames[0] == "*";
	assert imp.importAliases[0] == "JSX";
	assert imp.importSource == "./jsx";
}

test "export type star as namespace" {
	const imp = (stmtAt("export type * as T from \"./types\";", 0).data as ExportDeclData).exportedDecl.data as ImportDeclData;
	assert imp.importNames[0] == "*";
	assert imp.importAliases[0] == "T";
}
// Type alias — distinct paths: simple, generic, union, function type
test "type simple" { assert programOk("type ID = number;"); }

test "type generic" { assert programOk("type NodeResult = Result<Node, string>;"); }

test "type leading pipe" { assert programOk("type Data = | { x: number } | { y: string };"); }

test "type function" { assert programOk("type Handler = (a: string) => void;"); }
// Enum
test "enum" { assert programOk("enum Color { Red, Green, Blue }"); }

test "enum with values" { assert programOk("enum Status { Active = 1, Inactive = 0 }"); }
// Interface — distinct paths: simple, optional, extends
test "a quoted member name parses in an interface, a struct and a class" {
	assert programOk("interface P { \"data-id\": string; readonly \"aria-label\"?: string; }");
	assert programOk("struct K { \"http-equiv\": string; }");
	assert programOk("class C { \"data-probe\": string = \"p\"; static \"s-t\": int32 = 1; }");
}

test "interface" { assert programOk("interface Point { x: number; y: number; }"); }

test "interface optional" { assert programOk("interface Opt { value?: number; }"); }

test "interface optional fn field" { assert programOk("interface Opt { cb?: (x: int32) => int32; }"); }

test "struct optional field rejected" { assert !programOk("struct S { x?: number; }"); }

test "class optional method rejected" { assert !programOk("class C { m?(): void {} }"); }

test "interface extends" { assert programOk("interface Dog extends Animal { breed: string; }"); }

test "struct" { assert programOk("struct Point { x: number; y: number; }"); }

test "struct single field" { assert programOk("struct Id { value: number; }"); }

test "struct generic" { assert programOk("struct Box<T> { value: T; }"); }

test "export struct" { assert programOk("export struct Vec2 { x: number; y: number; }"); }

test "exported distinct modifier rejected" { assert !programOk("export distinct type EntityId = number;"); }

test "extern struct" { assert programOk("extern struct NativePoint { x: float64; y: float64; }"); }

test "an extern struct names its C tag with from before its field list" {
	const n = stmtAt("extern struct Stat from \"struct stat\" { st_mode: uint32; st_size: int64; }", 0);
	assert n.kind == NodeKind.StructDecl;
	assert n.flags.has(NodeFlag.ExternC);
	const d = n.data as InterfaceDeclData;
	assert d.nativeName == "struct stat";
	assert d.interfaceFields.length == 2;
	assert (stmtAt("extern struct Pt { x: int32; }", 0).data as InterfaceDeclData).nativeName == "";
	const opaque = stmtAt("extern struct Tag from \"struct T\";", 0);
	assert opaque.kind == NodeKind.ExternDecl && (opaque.data as ExternDeclData).nativeName == "struct T";
}

test "an extern struct refuses from after its field list or over a method body" {
	assert parseError("extern struct Stat { st_mode: uint32; } from \"struct stat\";").indexOf("before the field list") >= 0;
	assert parseError("extern struct Stat from \"struct stat\" { size(): int64; }").indexOf("must be a field list") >= 0;
}

test "struct field decorators keep name, arguments and order, one row per field" {
	const d = stmtAt("struct S { @a @b(1, x) f: int32; g: int32; }", 0).data as InterfaceDeclData;
	assert d.interfaceFieldDecorators.length == 2;
	assert d.interfaceFieldDecorators[0].length == 2;
	assert (d.interfaceFieldDecorators[0][0].data as MacroInvocationData).macroName == "a";
	assert !(d.interfaceFieldDecorators[0][0].data as MacroInvocationData).macroHasParens;
	const second = d.interfaceFieldDecorators[0][1].data as MacroInvocationData;
	assert second.macroName == "b" && second.macroHasParens && second.macroArgs.length == 2;
	assert second.macroArgs[1].kind == NodeKind.Identifier;
	assert d.interfaceFieldDecorators[1].length == 0;
}

test "interface field decorators parse on the shared field path" {
	const d = stmtAt("interface I { @a f: int32; g: int32; }", 0).data as InterfaceDeclData;
	assert d.interfaceFieldDecorators.length == 2 && d.interfaceFieldDecorators[0].length == 1;
}

test "struct field decorator with a dotted name keeps the whole name" {
	const d = stmtAt("struct S { @ns.seeds(\"a\") f: int32; }", 0).data as InterfaceDeclData;
	assert (d.interfaceFieldDecorators[0][0].data as MacroInvocationData).macroName == "ns.seeds";
}

test "struct field decorator with no field after it is a parse error" { assert !programOk("struct S { @a }"); }

test "struct field accepts no comptime block in place of a decorator" { assert !programOk("struct S { @comptime { } f: int32; }"); }

test "struct without decorators carries one empty row per field" {
	const d = stmtAt("struct S { f: int32; g: int32; }", 0).data as InterfaceDeclData;
	assert d.interfaceFieldDecorators.length == 2 && d.interfaceFieldDecorators[0].length == 0 && d.interfaceFieldDecorators[1].length == 0;
}

// Param features — exercises parseParamList + skipDefaultValue
test "rest param" { assert programOk("function f(...args) { return args; }"); }

test "default param" { assert programOk("function f(x = 5) { return x; }"); }

test "default param complex" { assert programOk("function f(x = [1, 2], y = {a: 3}) {}"); }

test "typed param" { assert programOk("function f(x: number, y: string) {}"); }

test "ref param" { assert programOk("function update(ref v: number): void {}"); }

test "ref struct param" { assert programOk("struct Vec2 { x: number; y: number; }\nfunction scale(ref v: Vec2): void {}"); }
// Enum with complex values — exercises skipDefaultValue depth tracking
test "enum initializer kept as an expression" { const d = stmtAt("enum E { A = 1 << 2, B, C = A | B }", 0).data as EnumDeclData; assert d.enumInits.length == 3 && d.enumInits[0].kind == NodeKind.BinaryExpr && d.enumInits[1] == null; }
test "enum negative value" { const d = stmtAt("enum E { A = -1, B }", 0).data as EnumDeclData; assert d.enumValues[0] == -1 && d.enumValues[1] == 0; }
test "extern enum negative value" { assert programOk("extern enum E { A = 0, B = -1, }"); }
// Var declarations
test "var decl" { assert programOk("var x = 1;"); }

test "var is VariableDecl" { assert stmtKind("var x = 1;") == NodeKind.VariableDecl; }

test "var declKind is Var" {
	const d = stmtAt("var x = 1;", 0).data as VariableDeclData;
	assert d.declKind == DeclKind.Var;
}

test "var declName" {
	const d = stmtAt("var x = 1;", 0).data as VariableDeclData;
	assert d.declName == "x";
}

test "var typed" { assert programOk("var x: number = 1;"); }
// Extern declarations — all 9 kinds
test "extern function" { assert programOk("extern function printf(fmt: string): void;"); }

test "extern class empty" { assert programOk("extern class FILE {}"); }

test "extern const" { assert programOk("extern const STDIN: FILE;"); }

test "extern enum" { assert programOk("extern enum Color { Red, Green }"); }

test "extern type" { assert programOk("extern type Ptr;"); }

test "extern var" { assert programOk("extern var errno: number;"); }

test "extern let" { assert programOk("extern let counter: number;"); }

test "extern interface" { assert programOk("extern interface Stream { read(): number; }"); }

test "extern macro" { assert programOk("extern macro @inject;"); }

test "extern function is FunctionDecl" { assert stmtKind("extern function f(): void;") == NodeKind.FunctionDecl; }

test "extern function has extern flag" {
	const d = stmtAt("extern function printf(fmt: string): void;", 0).data as FunctionDeclData;
	assert d.fnFlags == "extern";
}

test "extern const is ExternDecl" { assert stmtKind("extern const STDIN: int32;") == NodeKind.ExternDecl; }

test "extern name field" {
	const d = stmtAt("extern const STDIN: FILE;", 0).data as ExternDeclData;
	assert d.externName == "STDIN";
	assert d.externType == "FILE";
}

test "extern class kind" {
	// extern class with body → ClassDecl with ExternC flag
	assert stmtKind("extern class FILE {}") == NodeKind.ClassDecl;
}

test "extern var with type and from" {
	const d = stmtAt("extern var errno: int32 from \"ms_errno\";", 0).data as ExternDeclData;
	assert d.externKind == ExternKind.Var;
	assert d.externName == "errno";
	assert d.externType == "int32";
	assert d.nativeName == "ms_errno";
}

test "extern const no from" {
	const d = stmtAt("extern const STDIN: FILE;", 0).data as ExternDeclData;
	assert d.externKind == ExternKind.Const;
	assert d.nativeName == "";
}

test "extern class opaque" {
	const d = stmtAt("extern class FILE;", 0).data as ExternDeclData;
	assert d.externKind == ExternKind.Class;
	assert d.externType == "";
}

test "extern generics" { assert programOk("extern function sort<T>(arr: T[]): void;"); }

test "extern extends" { assert programOk("extern class Derived extends Base {}"); }

test "extern error" { assert !programOk("extern 42"); }

test "export extern function" { assert programOk("export extern function foo(x: number): void;"); }

test "export extern function is ExportDecl" { assert stmtKind("export extern function foo(): void;") == NodeKind.ExportDecl; }

test "extern function from" { assert programOk("extern function floor(x: number): number from \"msFloor\";"); }

test "extern function from nativeName" {
	const d = stmtAt("extern function floor(x: number): number from \"msFloor\";", 0).data as FunctionDeclData;
	assert d.fnName == "floor";
	assert d.nativeName == "msFloor";
	assert d.fnFlags == "extern";
}

test "extern function without from" {
	const d = stmtAt("extern function printf(fmt: string): void;", 0).data as FunctionDeclData;
	assert d.fnName == "printf";
	assert d.nativeName == "";
}

// Distinct type
test "distinct modifier rejected" { assert !programOk("distinct type UserId = number;"); }

test "distinct modifier rejected on a string alias" { assert !programOk("distinct type Email = string;"); }

test "distinct modifier rejected inside a block" { assert !programOk("function f(): void { distinct type Email = string; }"); }

test "distinct on the right-hand side" {
	const d = stmtAt("type Meters = distinct int32;", 0).data as TypeAliasDeclData;
	assert d.aliasIsDistinct;
	assert d.aliasName == "Meters";
	assert d.aliasType == "int32";
}

test "right-hand distinct keeps a generic alias type intact" {
	const d = stmtAt("type Rows = distinct Ref<int32>;", 0).data as TypeAliasDeclData;
	assert d.aliasIsDistinct;
	assert d.aliasType == "Ref<int32>";
}

test "right-hand distinct carries generic params" {
	const d = stmtAt("type Bits<E> = distinct uint32;", 0).data as TypeAliasDeclData;
	assert d.aliasIsDistinct;
	assert d.aliasGenericParams == "E";
	assert d.aliasType == "uint32";
}

test "exported right-hand distinct" {
	const e = stmtAt("export type Bits<E> = distinct uint32;", 0).data as ExportDeclData;
	const d = e.exportedDecl.data as TypeAliasDeclData;
	assert d.aliasIsDistinct;
	assert d.aliasType == "uint32";
}

test "right-hand distinct spans the whole union" {
	const d = stmtAt("type M = distinct int32 | null;", 0).data as TypeAliasDeclData;
	assert d.aliasIsDistinct;
	assert d.aliasType == "int32 | null";
}

test "distinct rejected on a variable annotation" { assert !programOk("const x: distinct int32 = 1;"); }

test "distinct rejected on a parameter" { assert !programOk("function f(x: distinct int32): void {}"); }

test "distinct rejected on an interface field" { assert !programOk("interface R { id: distinct int32; }"); }

test "distinct rejected before a discriminated union" { assert !programOk("type X = distinct match (k: E) { A => { a: int32 } };"); }

test "distinct rejected with no type after it" { assert !programOk("type X = distinct;"); }

test "distinct rejected twice over" { assert !programOk("type X = distinct distinct int32;"); }

test "type alias not distinct" {
	const d = stmtAt("type ID = number;", 0).data as TypeAliasDeclData;
	assert !d.aliasIsDistinct;
}
// Macro declaration
test "macro decl" { assert programOk("macro deriveEq(target) { return target; }"); }

test "macro is MacroDecl" { assert stmtKind("macro foo(x) { return x; }") == NodeKind.MacroDecl; }

test "macro name field" {
	const d = stmtAt("macro deriveEq(target) { return target; }", 0).data as MacroDeclData;
	assert d.macroDeclName == "deriveEq";
}

test "macro multi param" { assert programOk("macro foo(a, b, c) { return a; }"); }

test "macro params field" {
	const d = stmtAt("macro foo(a, b, c) { return a; }", 0).data as MacroDeclData;
	assert d.macroDeclParams.length == 3;
}

test "macro body is block" {
	const d = stmtAt("macro foo(x) { return x; }", 0).data as MacroDeclData;
	assert d.macroDeclBody.kind == NodeKind.BlockStmt;
}

test "macro return type" { assert programOk("macro foo(): Node { return x; }"); }

test "macro empty params" { assert programOk("macro noop() { }"); }

test "macro type parameters are carried" {
	const d = stmtAt("macro where<R, K>(this t: Table<R, K>, f: (row: R) => boolean): Node { return t; }", 0).data as MacroDeclData;
	assert d.macroDeclTypeParams == "R,K";
	assert d.macroDeclParams.length == 2;
	assert d.macroDeclParamTypes[1] == "(row: R) => boolean";
}

test "macro without type parameters carries none" {
	const d = stmtAt("macro foo(x) { return x; }", 0).data as MacroDeclData;
	assert d.macroDeclTypeParams == "";
}

test "async function" { assert programOk("async function f() {}"); }

test "generator function" { assert programOk("function* gen() { yield 1; }"); }

test "async generator" { assert programOk("async function* both() { yield 1; }"); }

test "export async" { assert programOk("export async function f() {}"); }

test "extension parses" { assert programOk("function f(this s: string) { return 1; }"); }

test "extension flags" {
	const n = stmtAt("function f(this s: string) { return 1; }", 0);
	const d = n.data as FunctionDeclData;
	assert d.fnFlags == "ext:s:string";
}

test "extension keeps receiver in params" {
	const n = stmtAt("function f(this s: string) { return 1; }", 0);
	const d = n.data as FunctionDeclData;
	assert d.params.length == 1;
	assert d.params[0] == "s";
}

test "extension with extra params" {
	const n = stmtAt("function f(this s: string, n: number) { return 1; }", 0);
	const d = n.data as FunctionDeclData;
	assert d.params.length == 2;
	assert d.params[0] == "s";
	assert d.params[1] == "n";
}

test "no receiver flags empty" {
	const n = stmtAt("function f(x: number) { return 1; }", 0);
	const d = n.data as FunctionDeclData;
	assert d.fnFlags == "";
}

test "object destructure" { assert stmtKind("const {a, b} = obj;") == NodeKind.DestructuringDecl; }

test "array destructure" { assert programOk("const [x, y] = arr;"); }

test "nested object" { assert programOk("const {a: {b, c}} = obj;"); }

test "object rest" { assert programOk("const {a, ...rest} = obj;"); }

test "array rest" { assert programOk("const [first, ...rest] = arr;"); }

test "let destructure" { assert programOk("let {x, y} = point;"); }

test "object destructure shorthand default" {
	const dd = stmtAt("const {a = 1} = obj;", 0).data as DestructuringDeclData;
	const pat = dd.destrPattern.data as ObjectPatternData;
	const prop = pat.patternProps[0].data as ObjectPatternPropData;
	assert prop.propKey == "a";
	assert prop.propDefault != null;
}

test "object destructure alias default" {
	const dd = stmtAt("const {k: alias = 2} = obj;", 0).data as DestructuringDeclData;
	const pat = dd.destrPattern.data as ObjectPatternData;
	const prop = pat.patternProps[0].data as ObjectPatternPropData;
	assert prop.propKey == "k";
	assert prop.propDefault != null;
}

test "object destructure without default" {
	const dd = stmtAt("const {a} = obj;", 0).data as DestructuringDeclData;
	const pat = dd.destrPattern.data as ObjectPatternData;
	const prop = pat.patternProps[0].data as ObjectPatternPropData;
	assert prop.propDefault == null;
}

test "array destructure default" {
	const dd = stmtAt("const [x = 3] = arr;", 0).data as DestructuringDeclData;
	const pat = dd.destrPattern.data as ArrayPatternData;
	assert pat.patternDefaults.length == 1;
	assert pat.patternDefaults[0] != null;
}

test "func destr param" { assert programOk("function f({x, y}) { return x; }"); }

test "func array param" { assert programOk("function f([a, b]) { return a; }"); }

test "arrow destr param" { assert programOk("const f = ({x}) => x;"); }
// Distinct member types
test "property" { assert programOk("class Foo { name: string; }"); }

test "method" { assert programOk("class Foo { greet() { return 1; } }"); }

function parsedMethod(source: string, index: int32 = 0): MethodDeclData {
	if (!programOk(source)) throw new Error("Invalid method fixture: " + source);
	const cls = stmtAt(source, 0).data as ClassDeclData;
	return cls.classBody[index].data as MethodDeclData;
}

test "class semicolon methods carry the existing overload flag" {
	assert parsedMethod("class C { read(x: int32): int32; }").methodFlags == "overload";
	const staticMethod = parsedMethod("class C { static read(x: int32): int32; }");
	assert staticMethod.methodIsStatic;
	assert staticMethod.methodFlags == "overload";
	assert parsedMethod("class C { read<T>(x: T): T; }").methodFlags == "gen:T|overload";
	assert parsedMethod("class C { async read<T>(x: T): T; }").methodFlags == "async|gen:T|overload";
	assert parsedMethod("class C { read(x: int32): int32 { return x; } }").methodFlags == "";
}

test "abstract and extern semicolon methods keep declaration meaning" {
	const abstractClass = stmtAt("abstract class C { abstract read<T>(x: T): T; }", 0).data as ClassDeclData;
	const abstractNode = abstractClass.classBody[0];
	assert abstractNode.flags.has(NodeFlag.Abstract);
	assert (abstractNode.data as MethodDeclData).methodFlags == "gen:T";
	assert parsedMethod("class C { extern read<T>(x: T): T; }").methodFlags == "extern|gen:T";
	assert parsedMethod("class C { extern async read(): int32; }").methodFlags == "extern_async";
	assert parsedMethod("class C { extern *read(): int32; }").methodFlags == "generator";
	assert parsedMethod("class C { extern async *read(): int32; }").methodFlags == "generator";
	const native = parsedMethod("class C { extern read(): int32 from \"hostRead\"; }");
	assert native.methodFlags == "extern";
	assert native.nativeName == "hostRead";
}

test "extern class methods keep ambient meaning through decorators" {
	const ambient = stmtAt("extern class Host { read<T>(x: T): T; }", 0);
	assert ambient.flags.has(NodeFlag.ExternC);
	const member = (ambient.data as ClassDeclData).classBody[0];
	assert (member.data as MethodDeclData).methodFlags == "gen:T";
	const decorated = stmtAt("extern class Host { @marker read(): int32; }", 0).data as ClassDeclData;
	const method = (decorated.classBody[0].data as DecoratedDeclData).decoratedNode;
	assert (method.data as MethodDeclData).methodFlags == "";
}

test "modifier words retain ordinary property identity" {
	const names = [
		"async", "static", "readonly", "abstract",
		"public", "private", "protected", "extern",
	];
	for (const name of names) {
		const source = "class C { " + name + ": int32 = 1; }";
		assert programOk(source);
		const cls = stmtAt(source, 0).data as ClassDeclData;
		const member = cls.classBody[0];
		assert member.kind == NodeKind.PropertyDecl;
		const property = member.data as PropertyDeclData;
		assert property.propName == name;
		assert !property.propIsStatic && !property.propIsReadonly;
		assert property.propVisibility == "";
		assert !member.flags.has(NodeFlag.Abstract);
	}
}

test "modifier words retain ordinary method identity" {
	const names = [
		"async", "static", "readonly", "abstract",
		"public", "private", "protected", "extern", "get", "set",
	];
	for (const name of names) {
		const source = "class C { " + name + "(): int32 { return 1; } }";
		const method = parsedMethod(source);
		assert method.methodName == name;
		assert method.methodFlags == "" && !method.methodIsStatic;
		assert method.methodVisibility == "";
	}
}

test "a generic keyword method is not a modifier" {
	const method = parsedMethod(
		"class C { async<T>(value: T): T { return value; } }",
	);
	assert method.methodName == "async" && method.methodFlags == "gen:T";
}

test "real class modifiers keep existing flags" {
	assert parsedMethod("class C { async work() {} }").methodFlags == "async";
	assert parsedMethod("class C { async *items() {} }").methodFlags ==
		"async_generator";
	assert parsedMethod("class C { static *items() {} }").methodIsStatic;
	assert parsedMethod("class C { public work() {} }").methodVisibility ==
		"public";
	assert parsedMethod("class C { extern work(): void; }").methodFlags ==
		"extern";
	const source = "abstract class C { private readonly value: int32 = 1; " +
		"abstract work(): int32; }";
	const cls = stmtAt(source, 0).data as ClassDeclData;
	const property = cls.classBody[0].data as PropertyDeclData;
	assert property.propIsReadonly && property.propVisibility == "private";
	assert cls.classBody[1].flags.has(NodeFlag.Abstract);
}

test "static can continue across a line break" {
	const method = parsedMethod("class C { static\nwork() {} }");
	assert method.methodIsStatic;
	const repeated = parsedMethod("class C { static static() {} }");
	assert repeated.methodName == "static" && repeated.methodIsStatic;
}

test "other modifiers stop at a line break" {
	for (const name of ["async", "readonly", "abstract", "private"]) {
		const source = "class C { " + name + "\nwork() {} }";
		const cls = stmtAt(source, 0).data as ClassDeclData;
		assert cls.classBody.length == 2;
		assert cls.classBody[0].kind == NodeKind.PropertyDecl;
		assert parsedMethod(source, 1).methodFlags == "";
	}
	const source = "class C { async /*\n*/ work() {} }";
	const cls = stmtAt(source, 0).data as ClassDeclData;
	assert cls.classBody.length == 2;
	assert parsedMethod("class C { async /*same line*/ work() {} }").methodFlags ==
		"async";
}

test "optional keyword property keeps its optional flag" {
	const cls = stmtAt("class C { async?: int32; }", 0).data as ClassDeclData;
	const member = cls.classBody[0];
	assert member.kind == NodeKind.PropertyDecl;
	assert member.flags.has(NodeFlag.Optional);
	assert (member.data as PropertyDeclData).propName == "async";
}

test "override modifier reaches the existing method flags on instance and static methods" {
	assert parsedMethod("class C { override m(): void {} }").methodFlags == "override";
	const method = parsedMethod("class C { static override m(): void {} }");
	assert method.methodFlags == "override" && method.methodIsStatic;
}

test "override modifier preserves async and generator flag segments" {
	assert parsedMethod("class C { override async m() {} }").methodFlags == "async|override";
	assert parsedMethod("class C { override *m() {} }").methodFlags == "generator|override";
	assert parsedMethod("class C { override async *m() {} }").methodFlags ==
		"async_generator|override";
}

test "override remains a contextual method and property name" {
	const method = parsedMethod("class C { override(): void {} }");
	assert method.methodName == "override" && method.methodFlags == "";
	const generic = parsedMethod("class C { override<T>(x: T): T { return x; } }");
	assert generic.methodName == "override" && !generic.methodFlags.contains("override");
	const cls = stmtAt("class C { override: string = \"field\"; }", 0).data as ClassDeclData;
	assert (cls.classBody[0].data as PropertyDeclData).propName == "override";
}

test "override does not become a modifier across a line break" {
	const source = "class C { override\nm(): void {} }";
	const cls = stmtAt(source, 0).data as ClassDeclData;
	assert cls.classBody[0].kind == NodeKind.PropertyDecl;
	assert parsedMethod(source, 1).methodFlags == "";
}

test "override is refused where its assertion cannot be represented" {
	assert !programOk("class C { override p: string = \"field\"; }");
	assert !programOk("class C { override get p(): string { return \"field\"; } }");
	assert !programOk("class C { override set p(value: string) {} }");
	assert !programOk("class C { override constructor() {} }");
}

test "constructor" { assert programOk("class Foo { constructor(x: number) { this.x = x; } }"); }

test "constructor signatures carry overload intent without a body" {
	const source = `class C {
		constructor(value: string);
		constructor(value: int32);
		constructor(value: string | int32) { value; }
	}`;
	assert programOk(source);
	const cls = stmtAt(source, 0).data as ClassDeclData;
	assert cls.classBody.length == 3;
	for (let i: int32 = 0; i < 2; i++) {
		const member = cls.classBody[i];
		assert member.kind == NodeKind.ConstructorDecl;
		const signature = member.data as ConstructorDeclData;
		assert signature.ctorFlags == "overload";
		assert signature.ctorBody.kind == NodeKind.BlockStmt;
		assert (signature.ctorBody.data as BlockStmtData).statements.length == 0;
	}
	const impl = cls.classBody[2].data as ConstructorDeclData;
	assert impl.ctorFlags == "";
	assert (impl.ctorBody.data as BlockStmtData).statements.length == 1;
}

test "a constructor signature refuses a parameter property" {
	assert parseError("class C {\n\tconstructor(private x: int32);\n\tconstructor(x: int32) {}\n}").indexOf("A parameter property is only allowed in a constructor implementation") >= 0;
	assert programOk("class C {\n\tconstructor(x: int32);\n\tconstructor(private x: int32) {}\n}");
}

test "constructor signatures retain positioned parameter metadata" {
	const source = `class C {
protected constructor(values: int32[]);
protected constructor(values: int32[] = [1]) { values; }
}`;
	assert programOk(source);
	const cls = stmtAt(source, 0).data as ClassDeclData;
	const member = cls.classBody[0];
	const signature = member.data as ConstructorDeclData;
	assert signature.ctorVisibility == "protected";
	assert signature.ctorParams[0] == "values";
	assert signature.ctorParamTypes[0] == "int32[]";
	assert member.typeExprs != null;
	assert member.typeExprs![0].kind == NodeKind.TypeArray;
	assert member.paramLocations != null;
	assert member.paramLocations![0].line == 2;
	assert member.location.line == 2 && member.location.endLine == 2;
	assert member.location.endColumn > member.location.column;
	const impl = cls.classBody[1].data as ConstructorDeclData;
	assert impl.ctorVisibility == "protected" && impl.ctorFlags == "";
	assert impl.ctorDefaults[0] != null;
}

test "constructor abstract modifiers remain distinct from class context" {
	const source = `abstract class C {
		constructor(value: string);
		constructor(value: string) {}
	}`;
	assert programOk(source);
	const ordinary = (stmtAt(source, 0).data as ClassDeclData).classBody[0];
	assert !ordinary.flags.has(NodeFlag.Abstract);
	assert (ordinary.data as ConstructorDeclData).ctorFlags == "overload";
	const explicit = stmtAt(
		"class C { abstract constructor(value: string) {} }", 0,
	).data as ClassDeclData;
	assert explicit.classBody[0].flags.has(NodeFlag.Abstract);
	const decorated = stmtAt(
		"class C { @marker constructor(value: string); }", 0,
	).data as ClassDeclData;
	const inner = (
		decorated.classBody[0].data as DecoratedDeclData
	).decoratedNode;
	assert (inner.data as ConstructorDeclData).ctorFlags == "overload";
}

test "extern constructors do not acquire overload signatures" {
	assert !programOk("extern class C { constructor(value: string); }");
	assert !programOk("class C { extern constructor(value: string); }");
	assert !programOk("class C { constructor(value: string) }");
	const source = "extern class C { constructor(value: string) {} }";
	assert programOk(source);
	const member = (stmtAt(source, 0).data as ClassDeclData).classBody[0];
	assert (member.data as ConstructorDeclData).ctorFlags == "";
}
// Modifiers — each tests a distinct parser path
test "extends" { assert programOk("class Dog extends Animal { bark() { return 1; } }"); }

test "static" { assert programOk("class Foo { static create() { return 1; } }"); }

test "static block" { assert programOk("class Foo { static x: int32 = 0;\n\tstatic { Foo.x = 7; } }"); }

test "static block keeps its statements" {
	const cls = stmtAt("class Foo { static { Foo.x = 7; } }", 0);
	assert cls.kind == NodeKind.ClassDecl;
	const body = (cls.data as ClassDeclData).classBody;
	assert body.length == 1;
	assert body[0].kind == NodeKind.BlockStmt;
}

test "abstract" { assert programOk("abstract class Shape { abstract area(): number; }"); }

test "getter setter" { assert programOk("class Foo { get name() { return 1; } set name(v: string) { this.x = v; } }"); }

test "export class" { assert programOk("export class Foo { x: number; }"); }

test "async method" { assert programOk("class Foo { async fetch() {} }"); }

test "generator method" { assert programOk("class Foo { *items() { yield 1; } }"); }
// Complex
test "multi members" { assert programOk("class Point { x: number; y: number; toString() { return 1; } }"); }

test "constructor public" { assert programOk("class Foo { constructor(public name: string) { } }"); }
// Generic classes — exercises skipGenericParams in context.ms
test "generic class" { assert programOk("class Container<T> { value: T; }"); }

test "generic extends" { assert programOk("class List<T> extends Base<T> {}"); }

test "multi generic" { assert programOk("class HashMap<K, V> { lookup(k: K): V {} }"); }

test "implements" { assert programOk("class Foo implements Bar {}"); }

test "a parameter list without its closing paren is an error" { assert !programOk("function f(a: int32, b: int32: int32 { return a; }"); }

test "a method parameter list without its closing paren is an error" { assert !programOk("class C { m(a: int32: void {} }"); }

function parseError(input: string): string {
	const r = parseSource(input, createDefineTable());
	if (r.ok) return "";
	return r.error;
}

test "an optional parameter parses in every parameter list" {
	assert programOk("function f(xs?: number[]): void { }");
	assert programOk("const a = (s?: string): string => \"\";");
	assert programOk("const a = function (n?: int32): int32 { return 1; };");
	assert programOk("class C { m(p?: C): int32 { return 1; } }");
	assert programOk("class C { constructor(n?: int32) { } }");
	assert programOk("extern function cf(x?: int32): void from \"abs\";");
	assert programOk("function f<T>(x?: T): void { }");
	assert programOk("type F = (a: int32, b?: string) => void;");
}

test "an initialized or optional parameter may follow an optional one" {
	assert programOk("function f(a?: int32, b: int32 = 2): void { }");
	assert programOk("function f(a?: int32, b?: int32): void { }");
	assert programOk("function f({ a }?: { a: int32 }): void;");
}

test "an optional parameter refuses an initializer" {
	assert parseError("function f(x?: int32 = 1): void { }").indexOf("Parameter cannot have question mark and initializer") >= 0;
}

test "a required parameter after an optional one is refused in a declaration and in a function type" {
	assert parseError("function f(x?: int32, y: int32): void { }").indexOf("A required parameter cannot follow an optional parameter") >= 0;
	assert parseError("type F = (x?: int32, y: int32) => void;").indexOf("A required parameter cannot follow an optional parameter") >= 0;
}

test "a rest parameter cannot be optional" {
	assert parseError("function f(...xs?: int32[]): void { }").indexOf("A rest parameter cannot be optional") >= 0;
}

test "a binding pattern parameter cannot be optional in an implementation signature" {
	assert parseError("function f({ a }?: { a: int32 }): void { }").indexOf("A binding pattern parameter cannot be optional in an implementation signature") >= 0;
	assert parseError("const g = ([a]?: int32[]) => a;").indexOf("A binding pattern parameter cannot be optional in an implementation signature") >= 0;
}

test "an optional receiver is refused" {
	assert parseError("function f(this?: int32): void { }").indexOf("The 'this' parameter cannot be optional") >= 0;
}

test "quoted object bindings carry their decoded key and direct alias" {
	const source = "const { \"a:b;c,d\": label = 3, ...rest } = value;";
	assert programOk(source);
	const data = stmtAt(source, 0).data as DestructuringDeclData;
	const pattern = data.destrPattern.data as ObjectPatternData;
	assert pattern.patternProps.length == 2;
	assert pattern.hasRestProp;
	const prop = pattern.patternProps[0].data as ObjectPatternPropData;
	assert prop.propKey == "a:b;c,d";
	assert prop.propAlias.kind == NodeKind.Identifier;
	assert prop.propDefault != null;
}

test "quoted direct bindings parse in parameter and iteration contexts" {
	assert programOk("function f({ \"x\": value }: { x: int32 }): int32 { return value; }");
	assert programOk("for (const { \"x\": value } of values) { log(value); }");
}

test "quoted keys stay gated inside unsupported nested patterns" {
	for (const source of [
		"function f([{ \"x\": value }]: { x: int32 }[]): void {}",
		"const { outer: { \"x\": value } } = source;",
		"const [{ \"x\": value }] = source;",
	]) {
		assert !programOk(source);
	}
}

test "quoted object binding keys require a direct identifier target" {
	for (const source of [
		"const { \"x\" } = value;",
		"const { \"x\" target } = value;",
		"const { \"x\": } = value;",
		"const { \"x\": 1 } = value;",
		"const { \"x\": { nested } } = value;",
		"const { \"x\": [nested] } = value;",
	]) {
		assert parseError(source).indexOf("Quoted object binding key") >= 0;
	}
}

test "quoted declaration bindings retain their annotation carrier" {
	const source = "const { \"x\": value }: { x: string } = src;";
	assert programOk(source);
	const node = stmtAt(source, 0);
	assert (node.data as DestructuringDeclData).destrType != "";
	assert node.typeExpr != null;
}


test "type alias replay preserves nested callbacks and a following declaration" {
	for (const annotation of [
		"(p: Array<Array<int32>>) => void",
		"(p: Array<Array<Array<int32>>>) => void",
		"{ cb: (p: Array<Array<int32>>) => void; }",
		"{ cb: (p: Array<Array<Array<int32>>>) => void; }",
	]) {
		for (const separator of ["; ", "\n"]) {
			const prefix = "type Callback = distinct ";
			const source = prefix + annotation + separator + "const after = 1;";
			const parsed = parseSource(source, createDefineTable());
			assert parsed.ok, parsed.ok ? "" : parsed.error;
			const statements = (parsed.value.data as ProgramData).programStmts;
			assert statements.length == 2;
			const alias = statements[0];
			assert (alias.data as TypeAliasDeclData).aliasIsDistinct;
			assert alias.typeExpr != null;
			assert alias.typeExpr!.location.column == prefix.byteLength + 1;
			assert alias.typeExpr!.location.endColumn
				== prefix.byteLength + annotation.byteLength + 1;
			assert statements[1].kind == NodeKind.VariableDecl;
			assert (statements[1].data as VariableDeclData).declName == "after";
		}
	}
}

test "type alias replay retains committed nested callback errors" {
	for (const annotation of [
		"(first?: Box<Box<int32>>, second: int32) => void",
		"{ cb: (first?: Box<Box<int32>>, second: int32) => void; }",
	]) {
		const error = parseError("type Bad = " + annotation + "; const after = 1;");
		assert error.contains(
			"A required parameter cannot follow an optional parameter",
		);
	}
}

test "nested callback defaults retain positioned earlier parameter references" {
	const source = "type Callback<T, U = (p: Array<Array<T>>) => T> = U;"
		+ " const after = 1;";
	const parsed = parseSource(source, createDefineTable());
	assert parsed.ok, parsed.ok ? "" : parsed.error;
	const statements = (parsed.value.data as ProgramData).programStmts;
	assert statements.length == 2;
	const defaults = statements[0].genericDefaults;
	assert defaults != null && defaults.length == 2;
	assert defaults![0] == null;
	const annotation = defaults![1];
	assert annotation != null && annotation.kind == NodeKind.TypeAnnotation;
	assert annotation!.typeExpr != null;
	const callback = annotation!.typeExpr!;
	assert callback.kind == NodeKind.TypeFunction;
	const signature = callback.data as TypeFunctionData;
	const outer = signature.typExprParams[0].data as TypeGenericData;
	const inner = outer.typExprArgs[0].data as TypeGenericData;
	const reference = inner.typExprArgs[0];
	assert reference.kind == NodeKind.Identifier;
	assert (reference.data as IdentifierData).name == "T";
	assert (signature.typExprReturn.data as IdentifierData).name == "T";
	assert reference.location.column > callback.location.column;
	assert (statements[1].data as VariableDeclData).declName == "after";
}
