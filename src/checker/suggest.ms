// Suggest — LSP intelligence layer
//
// Pure computation: typeToString, findNodeAtPosition, getSymbolAtCursor,
// formatHover, collectDiagnostics. No I/O, no protocol knowledge.
// Called by src/lsp/handlers.ms.

import { BlockStmtData, ForStmtData, ForOfStmtData, ArrowFunctionData, FunctionExprData, TryCatchStmtData, BuiltinKind } from "../ast/node";
import { Node, NodeKind, StringLiteralData, SourceLocation, makeLoc, createNodeAt, ProgramData, DeclKind, IdentifierData, MemberExprData, CallExprData, ArrayAccessData, BinaryExprData, ConditionalExprData, TypeAssertionData, UpdateExprData, VariableDeclData, FunctionDeclData, ObjectLiteralData, TryExprData, ClassDeclData, ActorDeclData, InterfaceDeclData, EnumDeclData, TypeAliasDeclData, ExportDeclData, ImportDeclData, HiddenStdConvData, HiddenDerefData, MethodDeclData, PropertyDeclData, ConstructorDeclData, NewExprData, NumberLiteralData, DecoratedDeclData, MacroDeclData, TestDeclData, ExternDeclData, ExternKind, DestructuringDeclData, ArrayPatternData, ObjectPatternData, ObjectPatternPropData, SpreadExprData, NodeFlag, Type, TypeKind, Symbol, SymbolKind } from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { stringLiteralValues } from "./fit";
import { heldAt, getMinArity, typeNameOf, unwrapRef, numberType, stringType, booleanType, voidType, nullType, noneType, isUnresolvedType, neverType, errorType, isResult, getResultOkType, getResultErrType, isAffineAwaitable, isMaybeType } from "./types";
import { ScopeKind, makeSymbol, hasFlag, SymbolFlag } from "./symbol";
import { CheckerContext, findModuleExports, findAllExtensionsByName, filterExtsByReceiverType, filterStaticExtsByOwner, getExtFnType, stripReceiverParam, SgSymRecord, sgSortRecords, extensionsOf } from "./context";
import { checkProgram } from "./checkPass";
import { parseSource, parseSourceLenient } from "../parser/statements/validation";
import { JSXElementData, JSXAttributeData, JSXSpreadAttributeData, TypeObjectData } from "../ast/node";
import { peelToStructOrUnion, positionalFieldsOf, hasGenericParams, createUnifyBindings, unifyType, substituteBound, isOutParam } from "./types";
import { declaringSymOf, fieldDeclarer, aliasObjectBody } from "./visibility";
import { nonNullMemberOfNullable } from "./compat";
import { lineOffset, lineText } from "../utils/sourceLines";
import { lex } from "../lexer/lexer";
import { Token, TokenKind } from "../lexer/token";
import { createDefineTable } from "../compiler/defines";

// ===== Data Types =====

export interface SgSuggest {
	sym: Symbol | null;    // symbol pointer for identity-based matching; null for synthetic suggests
	name: string;
	kind: SymbolKind;
	symType: Type | null;
	location: SourceLocation;
	modulePath: string;    // source file path (for cross-file navigation)
	containerName: string; // owning class/interface name (for display: "console.log")
	prefixScore: number;   // 0=None, 1=Substr, 2=Prefix
	scopeDepth: number;    // 0=innermost, higher=outer
	contextFit: boolean;   // type-context match
	sortText: string;      // the completion tier the query decided ("13": declared by a spread); "" ranks by scope
	isExported: boolean;   // from sym.isExported
	isMutable: boolean;    // from sym.isMutable (let vs const)
	usageCount: number;    // number of usages in current file (for completion ranking)
}

export interface SgDiagnostic {
	message: string;
	line: int32;
	column: int32;
	endLine: int32;   // 0 = same as line (single-line range)
	endColumn: int32; // 0 = use column+1
	severity: number;  // 1=Error, 2=Warning, 3=Info, 4=Hint
	tags: number;      // LSP DiagnosticTag (1=Unnecessary, 2=Deprecated)
}

export enum SgCompletionKind {
	Identifier,
	MemberAccess,
	TypeAnnotation,
	ObjectField,
	ImportPath,
	ImportName,
	StringLiteral,
}

export interface SgDocumentSymbol {
	name: string;
	kind: SymbolKind;
	location: SourceLocation;
	detail: string;    // type signature for outline view
	isMutable: boolean; // let/var vs const — for Constant(14) vs Variable(13) icon
	children: SgDocumentSymbol[];
}

export interface SgSignatureInfo {
	label: string;
	paramLabels: string[];
}

// ===== sgFindCallExprByCalleeLocation =====
//
// Locate a CallExpr in `program` whose `d.callee.location` matches
// `(line, col)` exactly. Used by hover to look up overload resolution
// results stored on the CallExpr (`cd.resolvedOverloadIdx`).
//
// Rationale (Phase 5 hover architecture):
//   - The symRecord for an overloaded callee identifier stores the PRIMARY
//     sym so find-references / goto-def work across all call sites.
//   - Hover on an overloaded call needs the RESOLVED overload's signature,
//     which lives on the parent CallExpr, not the Identifier.
//   - This walker bridges the two: given the cursor position, it finds the
//     enclosing CallExpr whose callee is that Identifier and returns it.
//
// Returns null when no enclosing CallExpr matches. That includes the case
// where the Identifier is used as a value (`const f = area`), in which case
// the hover presenter falls back to the primary type — the correct answer.
//
// Cost: O(nodes in the file). Acceptable at hover latency targets; the
// cursor is a single position and the walker short-circuits on the first hit.

export function sgFindCallExprByCalleeLocation(program: Node, line: int32, col: int32): Node | null {
	if (program == null) return null;
	return findCallExprHelper(program, line, col);
}

function findCallExprHelper(node: Node, line: int32, col: int32): Node | null {
	if (node == null) return null;
	if (node.kind == NodeKind.CallExpr) {
		const cd = node.data as CallExprData;
		if (cd.callee != null && cd.callee.location != null
				&& cd.callee.location.line == line
				&& cd.callee.kind == NodeKind.Identifier) {
			const cid = cd.callee.data as IdentifierData;
			const start = cd.callee.location.column;
			if (col >= start && col < start + cid.name.length) {
				return node;
			}
		}
	}
	let found: Node | null = null;
	forEachChild(node, (child: Node): void => {
		if (found == null) {
			const hit = findCallExprHelper(child, line, col);
			if (hit != null) {
				found = hit;
			}
		}
	});
	return found;
}

export const FIELD_NO_CONTAINER: int32 = -1;
export const FIELD_NOT_DECLARED_HERE: int32 = 0;

export function sgFieldDeclLine(program: Node, container: SourceLocation, field: string): int32 {
	let decl: Node | null = null;
	walkForContainer(program, container, (found: Node): void => {
		if (decl == null) decl = found;
	});
	if (decl == null) return FIELD_NO_CONTAINER;
	return fieldLineIn(decl, field);
}

function walkForContainer(node: Node, at: SourceLocation, found: (n: Node) => void): void {
	if (node == null) return;
	const isContainer = node.kind == NodeKind.InterfaceDecl || node.kind == NodeKind.StructDecl
		|| node.kind == NodeKind.ClassDecl || node.kind == NodeKind.ActorDecl || node.kind == NodeKind.TypeAliasDecl;
	if (isContainer && node.location.line == at.line && node.location.column == at.column) {
		found(node);
		return;
	}
	forEachChild(node, (child: Node): void => walkForContainer(child, at, found));
}

function fieldLineIn(decl: Node, field: string): int32 {
	if (decl.kind == NodeKind.TypeAliasDecl) {
		const body = aliasObjectBody(decl);
		if (body == null) return FIELD_NOT_DECLARED_HERE;
		const at = (body.data as TypeObjectData).typExprFieldNames.indexOf(field);
		return at >= 0 && body.paramLocations != null && at < body.paramLocations.length ? body.paramLocations[at].line : FIELD_NOT_DECLARED_HERE;
	}
	if (decl.kind == NodeKind.InterfaceDecl || decl.kind == NodeKind.StructDecl) {
		const d = decl.data as InterfaceDeclData;
		for (let i = 0; i < d.interfaceFields.length; i += 1) {
			if (d.interfaceFields[i] == field && decl.paramLocations != null && i < decl.paramLocations.length) return decl.paramLocations[i].line;
		}
		return FIELD_NOT_DECLARED_HERE;
	}
	const body = decl.kind == NodeKind.ClassDecl ? (decl.data as ClassDeclData).classBody : (decl.data as ActorDeclData).actorBody;
	for (const member of body) {
		let m = member;
		if (m.kind == NodeKind.DecoratedDecl) m = (m.data as DecoratedDeclData).decoratedNode;
		if (m.kind == NodeKind.PropertyDecl && (m.data as PropertyDeclData).propName == field) return m.location.line;
	}
	return FIELD_NOT_DECLARED_HERE;
}

// ===== sgQueryAtPosition — binary search on check-time records =====
// Replaces the fragile AST walker (sgFindNodeAtPosition + sgGetSymbolAtCursor).
// Records are sorted by (line, col) after check completes.

function sortedRecords(ctx: CheckerContext): SgSymRecord[] {
	sgSortRecords(ctx.symRecords);
	return ctx.symRecords;
}

export function sgQueryAtPosition(ctx: CheckerContext, line: int32, col: int32): SgSuggest {
	if (ctx.symRecords == null || ctx.symRecords.length == 0) return null as unknown as SgSuggest;
	const records = sortedRecords(ctx);
	// Binary search for first record on this line
	let lo = 0;
	let hi = records.length - 1;
	while (lo <= hi) {
		const mid = (lo + hi) as int32 >> 1;
		if (records[mid].line < line) {
			lo = mid + 1;
		} else {
			hi = mid - 1;
		}
	}
	// Linear scan records on this line for col match
	let i = lo;
	while (i < records.length && records[i].line == line) {
		const rec = records[i];
		if (col >= rec.col && col < rec.colEnd && !isLiteralContextRecord(rec)) {
			return sgSuggestFromRecord(rec);
		}
		i = i + 1;
	}
	return null as unknown as SgSuggest;
}

// Contextual-type variant: only the ObjectLiteral side-channel records
// (sym === null, kind Interface). A macro-emitted call stamps its callee at the
// literal's own position — that function record must not shadow the literal's
// contextual type when completing object fields.
export function sgQueryContextualTypeAt(ctx: CheckerContext, line: int32, col: int32): SgSuggest {
	if (ctx.symRecords == null || ctx.symRecords.length == 0) return null as unknown as SgSuggest;
	const records = sortedRecords(ctx);
	let lo = 0;
	let hi = records.length - 1;
	while (lo <= hi) {
		const mid = (lo + hi) as int32 >> 1;
		if (records[mid].line < line) {
			lo = mid + 1;
		} else {
			hi = mid - 1;
		}
	}
	let i = lo;
	while (i < records.length && records[i].line == line) {
		const rec = records[i];
		if (rec.sym == null && rec.kind == SymbolKind.Interface && rec.symType != null
				&& col >= rec.col && col < rec.colEnd) {
			return sgSuggestFromRecord(rec);
		}
		i = i + 1;
	}
	return null as unknown as SgSuggest;
}

function sgSuggestFromRecord(rec: SgSymRecord): SgSuggest {
	// Use sym.location if valid, otherwise fall back to record's own position.
	// Catches symbols created with default location {0, 0} (e.g. synthetic field syms).
	let loc: SourceLocation = makeLoc(rec.line, rec.col);
	if (rec.sym != null && rec.sym.location != null && rec.sym.location.line > 0) {
		loc = rec.sym.location;
	}
	const modPath = rec.sym != null && rec.sym.modulePath != null ? rec.sym.modulePath : "";
	return {
		sym: rec.sym,
		name: rec.name,
		kind: rec.kind,
		symType: rec.symType,
		location: loc,
		modulePath: modPath,
		containerName: rec.containerName,
		prefixScore: 0,
		scopeDepth: 0,
		sortText: "", contextFit: false,
		isExported: rec.sym != null ? hasFlag(rec.sym, SymbolFlag.Exported) : false,
		isMutable: rec.sym != null ? hasFlag(rec.sym, SymbolFlag.Mutable) : false,
		usageCount: 0,
	};
}

// ===== sgQueryBySym — find all records matching a symbol by pointer identity =====
// Reference-aligned: uses sym pointer identity (not name string) to avoid false positives
// with shadowed or aliased symbols. Falls back to name+modulePath for cross-module.

export function sgQueryBySym(ctx: CheckerContext, targetSym: Symbol | null): SgSymbolRef[] {
	const result: SgSymbolRef[] = [];
	if (ctx.symRecords == null || targetSym == null) return result;
	const records = sortedRecords(ctx);
	let i = 0;
	while (i < records.length) {
		const rec = records[i];
		if (rec.sym == targetSym) {
			result.push({ name: rec.name, line: rec.line, col: rec.col, nameLen: rec.colEnd - rec.col, isDecl: rec.isDecl });
		}
		i = i + 1;
	}
	return result;
}

// ===== sgTypeToString — full recursive type formatting =====

export function sgTypeToString(t: Type | null): string {
	return sgTypeToStringDepth(t, 0);
}

function sgTypeToStringDepth(t: Type | null, depth: number): string {
	if (t == null) return "unknown";
	if (depth > 10) return "...";

	const prim = match (t.kind) {
		TypeKind.Number => "number", TypeKind.String => "string",
		TypeKind.Boolean => "boolean", TypeKind.Void => "void",
		TypeKind.Null => "null",
		TypeKind.Never => "never", TypeKind.Error => "error",
		TypeKind.Int8 => "int8", TypeKind.Int16 => "int16",
		TypeKind.Int32 => "int32", TypeKind.Int64 => "int64",
		TypeKind.Uint8 => "uint8", TypeKind.Uint16 => "uint16",
		TypeKind.Uint32 => "uint32", TypeKind.Uint64 => "uint64",
		TypeKind.Float32 => "float32", TypeKind.Float64 => "float64",
		TypeKind.CString => "cstring",
		TypeKind.BigInt => "bigint",
		TypeKind.Char => "char",
		TypeKind.StringLiteral => "\"" + t.typeName + "\"",
		_ => "",
	};
	if (prim.length > 0) return prim;

	// Maybe<T> is the value-type carrier the resolver wraps `T | null` into.
	// Hover must show what the user wrote, never the `{ value, present }` shape.
	if (isMaybeType(t)) return sgTypeToStringDepth(t.typeReturn, depth + 1) + " | null";

	if (t.kind == TypeKind.Array) {
		const elem = sgTypeToStringDepth(t.typeReturn, depth + 1);
		return elem + "[]";
	}

	if (t.kind == TypeKind.Struct) {
		// Named struct with a real name (not internal __anon*)
		if (t.typeName.length > 0 && sgFindSubstring(t.typeName, "__anon") < 0) return t.typeName;
		// Anonymous/inline struct: { key: type, ... } — TypeScript style
		if (t.typeNames != null && t.typeNames.length > 0) {
			let result = "{ ";
			for (let i = 0; i < t.typeNames.length; i = i + 1) {
				if (i > 0) result = result + "; ";
				result = result + t.typeNames[i] + ": ";
				if (i < t.typeChildren.length) {
					result = result + sgTypeToStringDepth(t.typeChildren[i], depth + 1);
				}
			}
			result = result + " }";
			return result;
		}
		return "{}";
	}

	if (t.kind == TypeKind.Function) {
		let result = "(";
		for (let i = 0; i < t.typeChildren.length; i = i + 1) {
			if (i > 0) result = result + ", ";
			result = result + sgParamText(t, i, depth + 1);
		}
		result = result + ") => " + sgTypeToStringDepth(t.typeReturn, depth + 1);
		return result;
	}

	if (t.kind == TypeKind.Enum) return t.typeName;
	if (t.kind == TypeKind.EnumLiteral) {
		if (t.typeNames != null && t.typeNames.length > 0) {
			return t.typeName + "." + t.typeNames[0];
		}
		return t.typeName;
	}

	if (t.kind == TypeKind.Union) {
		let result = "";
		for (let i = 0; i < t.typeChildren.length; i = i + 1) {
			if (i > 0) result = result + " | ";
			result = result + sgTypeToStringDepth(t.typeChildren[i], depth + 1);
		}
		return result;
	}

	if (t.kind == TypeKind.Tuple) {
		let result = "[";
		for (let i = 0; i < t.typeChildren.length; i = i + 1) {
			if (i > 0) result = result + ", ";
			result = result + sgTypeToStringDepth(t.typeChildren[i], depth + 1);
		}
		result = result + "]";
		return result;
	}

	if (isResult(t)) {
		const ok = sgTypeToStringDepth(getResultOkType(t), depth + 1);
		const err = sgTypeToStringDepth(getResultErrType(t), depth + 1);
		return "Result<" + ok + ", " + err + ">";
	}

	if (t.kind == TypeKind.Ref) {
		// Ref<T> is an implementation detail (class = heap pointer + RC).
		// Show just the inner type name — TypeScript doesn't expose ref/ptr.
		return sgTypeToStringDepth(t.typeReturn, depth + 1);
	}

	if (t.kind == TypeKind.Ptr) {
		// Ptr<T> is also an implementation detail — show inner type.
		return sgTypeToStringDepth(t.typeReturn, depth + 1);
	}

	if (t.kind == TypeKind.Distinct) {
		return "distinct " + sgTypeToStringDepth(t.typeReturn, depth + 1);
	}

	if (t.kind == TypeKind.Span) {
		return "Span<" + sgTypeToStringDepth(t.typeReturn, depth + 1) + ">";
	}

	if (t.kind == TypeKind.Var) {
		return sgTypeToStringDepth(t.typeReturn, depth + 1);
	}

	if (t.kind == TypeKind.Borrow) {
		return sgTypeToStringDepth(t.typeReturn, depth + 1);
	}

	if (t.kind == TypeKind.SizedArray) {
		return sgTypeToStringDepth(t.typeReturn, depth + 1) + "[" + String(t.typeValue as int64) + "]";
	}

	if (t.kind == TypeKind.GenericParam) return t.typeName;

	if (t.kind == TypeKind.GenericInstance) {
		let result = sgTypeToStringDepth(t.typeExtra, depth + 1);
		result = result + "<";
		for (let i = 0; i < t.typeChildren.length; i = i + 1) {
			if (i > 0) result = result + ", ";
			result = result + sgTypeToStringDepth(t.typeChildren[i], depth + 1);
		}
		result = result + ">";
		return result;
	}

	return "unknown";
}

// ===== sgFormatHover — markdown hover info =====

// Find substring in string. Returns index or -1.
function sgFindSubstring(haystack: string, needle: string): int32 {
	if (needle.byteLength == 0) return 0;
	if (needle.byteLength > haystack.byteLength) return -1;
	const limit = haystack.byteLength - needle.byteLength;
	for (let i = 0; i <= limit; i = i + 1) {
		let match = true;
		for (let j = 0; j < needle.byteLength; j = j + 1) {
			if (haystack.byteAt(i + j) != needle.byteAt(j)) {
				match = false;
				break;
			}
		}
		if (match) return i;
	}
	return -1;
}

function sgSymbolKindName(kind: SymbolKind): string {
	return match (kind) {
		SymbolKind.Variable => "variable",
		SymbolKind.Function => "function",
		SymbolKind.Class => "class",
		SymbolKind.Interface => "interface",
		SymbolKind.Struct => "struct",
		SymbolKind.TypeAlias => "type",
		SymbolKind.Enum => "enum",
		SymbolKind.Parameter => "parameter",
		SymbolKind.Property => "property",
		SymbolKind.Method => "method",
		SymbolKind.EnumMember => "enum member",
		SymbolKind.Actor => "actor",
		SymbolKind.Module => "module",
		SymbolKind.Macro => "macro",
		SymbolKind.Temp => "variable",
	};
}

// Format parameter list: (a: number, b: string) or multiline if too wide.
// A parameter past the signature's minimum arity is optional: written `name?: T`, its type
// without the `| null` the optional form adds.
function sgParamText(t: Type, i: int32, depth: number): string {
	const param = t.typeChildren[i];
	const named = i < t.typeNames.length && t.typeNames[i].length > 0;
	const optional = named && i >= getMinArity(t) && param != null && param.kind != TypeKind.Varargs;
	const shown = !optional ? param : isMaybeType(param) ? param.typeReturn : nonNullMemberOfNullable(param) ?? param;
	const text = sgTypeToStringDepth(shown, depth);
	if (!named) return text;
	return t.typeNames[i] + (optional ? "?: " : ": ") + text;
}

function sgParamMode(param: Type | null): string {
	if (param == null || param.kind != TypeKind.Var) return "";
	return isOutParam(param) ? "out " : "ref ";
}

function sgFormatParamList(t: Type): string {
	let inline = "(";
	for (let i = 0; i < t.typeChildren.length; i = i + 1) {
		if (i > 0) inline = inline + ", ";
		inline = inline + sgParamMode(t.typeChildren[i]) + sgParamText(t, i, 0);
	}
	inline = inline + ")";
	// If short enough, use inline
	if (inline.length <= 80 || t.typeChildren.length <= 1) return inline;
	// Multiline: one param per line
	let result = "(\n";
	for (let i = 0; i < t.typeChildren.length; i = i + 1) {
		result = result + "  ";
		result = result + sgParamMode(t.typeChildren[i]) + sgParamText(t, i, 0);
		if (i < t.typeChildren.length - 1) result = result + ",";
		result = result + "\n";
	}
	result = result + ")";
	return result;
}

// Format function type as declaration: function name(params): returnType
function sgFormatFuncDecl(name: string, t: Type): string {
	return "function " + name + sgFormatParamList(t) + ": " + sgTypeToString(t.typeReturn);
}

// Format struct/interface/class fields as multiline "  field: type;\n" for hover display.
// Unwraps Ref to reach the inner Struct. Returns "" if no fields.
function sgFormatStructFields(t: Type | null): string {
	if (t == null) return "";
	let st = t;
	if (st.kind == TypeKind.Ref && st.typeReturn != null) st = st.typeReturn;
	if (st.kind != TypeKind.Struct || st.typeNames == null || st.typeNames.length == 0) return "";
	let result = "";
	for (let i = 0; i < st.typeNames.length; i = i + 1) {
		result = result + "  " + st.typeNames[i] + ": ";
		if (i < st.typeChildren.length) {
			result = result + sgTypeToString(heldAt(st, i as int32) ?? st.typeChildren[i]);
		} else {
			result = result + "unknown";
		}
		result = result + ";\n";
	}
	return result;
}

// Build a Set of extension method names from the ExtensionRegistry.
// Used to filter prelude extensions from global completion (they only appear via member access).
function sgBuildExtensionNameSet(ctx: CheckerContext): HashSet<string> {
	const names: HashSet<string> = new HashSet<string>();
	if (ctx.extensionRegistry != null) {
		for (const m of extensionsOf(ctx.extensionRegistry)) {
			names.add(m.methodName);
		}
	}
	return names;
}

function sgIsAlias(suggest: SgSuggest): boolean {
	if (suggest.sym == null) return false;
	return suggest.sym.name != suggest.name;
}

export function sgFormatHover(suggest: SgSuggest): string {
	if (suggest == null) return "";
	const typeStr = sgTypeToString(suggest.symType);
	const aliasPrefix = sgIsAlias(suggest) ? "(alias) " : "";
	// Variable/Parameter: const x: number / let x: number / parameter x: string
	if (suggest.kind == SymbolKind.Variable || suggest.kind == SymbolKind.Parameter) {
		let kw = "";
		if (suggest.kind == SymbolKind.Parameter) {
			kw = "(parameter)";
		} else {
			if (suggest.isMutable) { kw = "let"; } else { kw = "const"; }
		}
		const varStructFields = typeStr.startsWith("{") ? sgFormatStructFields(suggest.symType) : "";
		if (varStructFields != "") {
			return "```metascript\n" + aliasPrefix + kw + " " + suggest.name + ": {\n" + varStructFields + "}\n```";
		}
		return "```metascript\n" + aliasPrefix + kw + " " + suggest.name + ": " + typeStr + "\n```";
	}
	// Function: function name(params): returnType
	if (suggest.kind == SymbolKind.Function) {
		if (suggest.symType != null && suggest.symType.kind == TypeKind.Function) {
			return "```metascript\n" + aliasPrefix + sgFormatFuncDecl(suggest.name, suggest.symType) + "\n```";
		}
		return "```metascript\n" + aliasPrefix + "function " + suggest.name + "\n```";
	}
	// Method: (method) Container.name(params): returnType — TS-Go: "(method) " prefix
	if (suggest.kind == SymbolKind.Method) {
		const container = suggest.containerName != null && suggest.containerName != ""
			? suggest.containerName + "." : "";
		if (suggest.symType != null && suggest.symType.kind == TypeKind.Function) {
			return "```metascript\n" + aliasPrefix + "(method) " + container + suggest.name + sgFormatParamList(suggest.symType) + ": " + sgTypeToString(suggest.symType.typeReturn) + "\n```";
		}
		return "```metascript\n" + aliasPrefix + "(method) " + container + suggest.name + "\n```";
	}
	// EnumMember: (enum member) Name = value — TS-Go: "(enum member) " prefix with literal value
	if (suggest.kind == SymbolKind.EnumMember) {
		return "```metascript\n" + aliasPrefix + "(enum member) " + suggest.name + " = " + typeStr + "\n```";
	}
	// Property: (property) Container.name: type — TS-Go: "(property) " prefix
	if (suggest.kind == SymbolKind.Property) {
		let propContainer = "";
		if (suggest.containerName != null && suggest.containerName != "") {
			if (sgFindSubstring(suggest.containerName, "__anon") < 0) {
				propContainer = suggest.containerName + ".";
			}
		}
		return "```metascript\n" + aliasPrefix + "(property) " + propContainer + suggest.name + ": " + typeStr + "\n```";
	}
	// Interface/Struct/Class: show keyword + name + fields
	if (suggest.kind == SymbolKind.Interface || suggest.kind == SymbolKind.Struct || suggest.kind == SymbolKind.Class) {
		const kw = match (suggest.kind) {
			SymbolKind.Interface => "interface",
			SymbolKind.Struct => "struct",
			_ => "class",
		};
		const fields = sgFormatStructFields(suggest.symType);
		if (fields == "") {
			return "```metascript\n" + aliasPrefix + kw + " " + suggest.name + "\n```";
		}
		return "```metascript\n" + aliasPrefix + kw + " " + suggest.name + " {\n" + fields + "}\n```";
	}
	// Enum: enum Name — TS-Go: just the name, no members
	if (suggest.kind == SymbolKind.Enum) {
		return "```metascript\n" + aliasPrefix + "enum " + suggest.name + "\n```";
	}
	// TypeAlias: type T = underlying
	if (suggest.kind == SymbolKind.TypeAlias) {
		return "```metascript\n" + aliasPrefix + "type " + suggest.name + " = " + typeStr + "\n```";
	}
	// Fallback
	const kindName = sgSymbolKindName(suggest.kind);
	return "```metascript\n" + aliasPrefix + "(" + kindName + ") " + suggest.name + ": " + typeStr + "\n```";
}

// Hover documentation section — doc comments only (TS-Go: no file paths in hover)
export function sgFormatHoverDoc(suggest: SgSuggest, docComment: string): string {
	if (suggest == null) return "";
	// PARALOCK Phase 9: affine hint for spawn-origin `Promise<T>`
	if (suggest.symType != null && isAffineAwaitable(suggest.symType)) {
		const hint = "Promise (affine, scope-bound) — from spawn(), must be awaited before scope exits (PARALOCK R1)";
		if (docComment != "") return docComment + "\n\n" + hint;
		return hint;
	}
	return docComment;
}

// Built-in documentation for well-known symbols — sourced from TypeScript lib.es5.d.ts / lib.dom.d.ts JSDoc
export function sgBuiltinDoc(name: string, containerName: string): string {
	// console methods (lib.dom.d.ts Console interface)
	if (containerName == "console") {
		if (name == "log") return "The **`console.log()`** static method outputs a message to the console.\n\n[MDN Reference](https://developer.mozilla.org/docs/Web/API/console/log_static)";
		if (name == "error") return "The **`console.error()`** static method outputs a message to the console at the 'error' log level.\n\n[MDN Reference](https://developer.mozilla.org/docs/Web/API/console/error_static)";
		if (name == "warn") return "The **`console.warn()`** static method outputs a message to the console at the 'warning' log level.\n\n[MDN Reference](https://developer.mozilla.org/docs/Web/API/console/warn_static)";
		if (name == "info") return "The **`console.info()`** static method outputs a message to the console at the 'info' log level.\n\n[MDN Reference](https://developer.mozilla.org/docs/Web/API/console/info_static)";
		if (name == "debug") return "The **`console.debug()`** static method outputs a message to the console at the 'debug' log level.\n\n[MDN Reference](https://developer.mozilla.org/docs/Web/API/console/debug_static)";
		if (name == "assert") return "The **`console.assert()`** static method writes an error message to the console if the assertion is false.\n\n[MDN Reference](https://developer.mozilla.org/docs/Web/API/console/assert_static)";
		if (name == "clear") return "The **`console.clear()`** static method clears the console if possible.\n\n[MDN Reference](https://developer.mozilla.org/docs/Web/API/console/clear_static)";
		if (name == "time") return "The **`console.time()`** static method starts a timer you can use to track how long an operation takes.\n\n[MDN Reference](https://developer.mozilla.org/docs/Web/API/console/time_static)";
		if (name == "timeEnd") return "The **`console.timeEnd()`** static method stops a timer that was previously started.\n\n[MDN Reference](https://developer.mozilla.org/docs/Web/API/console/timeEnd_static)";
		return "";
	}
	// JSON methods (lib.es5.d.ts JSON interface)
	if (containerName == "JSON") {
		if (name == "parse") return "Converts a JavaScript Object Notation (JSON) string into an object.\n\n@param `text` \u2014 A valid JSON string.\n\n@param `reviver` \u2014 A function that transforms the results. This function is called for each member of the object. If a member contains nested objects, the nested objects are transformed before the parent object is.\n\n@throws {SyntaxError} If `text` is not valid JSON.";
		if (name == "stringify") return "Converts a JavaScript value to a JavaScript Object Notation (JSON) string.\n\n@param `value` \u2014 A JavaScript value, usually an object or array, to be converted.\n\n@param `replacer` \u2014 A function that transforms the results.\n\n@param `space` \u2014 Adds indentation, white space, and line break characters to the return-value JSON text to make it easier to read.\n\n@throws {TypeError} If a circular reference or a BigInt value is found.";
		return "";
	}
	// JSON variable hover (lib.es5.d.ts)
	if (name == "JSON" && containerName == "") return "An intrinsic object that provides functions to convert JavaScript values to and from the JavaScript Object Notation (JSON) format.";
	// Math methods (lib.es5.d.ts Math interface)
	if (containerName == "Math") {
		if (name == "floor") return "Returns the greatest integer value less than or equal to its numeric argument.";
		if (name == "ceil") return "Returns the smallest integer greater than or equal to its numeric argument.";
		if (name == "round") return "Returns a supplied numeric expression rounded to the nearest integer.";
		if (name == "abs") return "Returns the absolute value of a number (the value without regard to whether it is positive or negative).";
		if (name == "sqrt") return "Returns the square root of a number.";
		if (name == "min") return "Returns the smaller of a set of supplied numeric expressions.";
		if (name == "max") return "Returns the larger of a set of supplied numeric expressions.";
		if (name == "pow") return "Returns the value of a base expression taken to a specified power.\n\n@param `x` \u2014 The base value of the expression.\n\n@param `y` \u2014 The exponent value of the expression.";
		if (name == "random") return "Returns a pseudorandom number between 0 and 1.";
		if (name == "trunc") return "Returns the integral part of a numeric expression, `x`, removing any fractional digits. If `x` is already an integer, the result is `x`.";
		if (name == "sign") return "Returns the sign of the `x`, indicating whether `x` is positive, negative, or zero.\n\n@param `x` \u2014 The numeric expression to test.";
		if (name == "log") return "Returns the natural logarithm (base e) of a number.";
		if (name == "log2") return "Returns the base 2 logarithm of a number.";
		if (name == "log10") return "Returns the base 10 logarithm of a number.";
		if (name == "PI") return "The mathematical constant e. This is Euler's number, the base of natural logarithms.";
		if (name == "E") return "The number whose value is the ratio of the circumference of a circle to its diameter.";
		return "";
	}
	// Result methods
	if (containerName == "Result") {
		if (name == "ok") return "Creates a successful Result wrapping the given value.";
		if (name == "err") return "Creates an error Result wrapping the given error.";
		return "";
	}
	// String methods (lib.es5.d.ts String interface)
	if (name == "length") return "Returns the length of a String object.";
	if (name == "toString") return "Returns a string representation of an object.";
	if (name == "charAt") return "Returns the character at the specified index.\n\n@param `pos` \u2014 The zero-based index of the desired character.";
	if (name == "charCodeAt") return "Returns the Unicode value of the character at the specified location.\n\n@param `index` \u2014 The zero-based index of the desired character.";
	if (name == "indexOf") return "Returns the position of the first occurrence of a substring.\n\n@param `searchString` \u2014 The substring to search for in the string.";
	if (name == "slice") return "Returns a section of a string or array.\n\n@param `start` \u2014 The index to the beginning of the specified portion.\n\n@param `end` \u2014 The index to the end of the specified portion (exclusive).";
	if (name == "substring") return "Returns the substring at the specified location within a String object.";
	if (name == "toLowerCase") return "Converts all the alphabetic characters in a string to lowercase.";
	if (name == "toUpperCase") return "Converts all the alphabetic characters in a string to uppercase.";
	if (name == "trim") return "Removes the leading and trailing white space and line terminator characters from a string.";
	if (name == "split") return "Split a string into substrings using the specified separator and return them as an array.\n\n@param `separator` \u2014 A string that identifies character or characters to use in separating the string.";
	if (name == "replace") return "Replaces text in a string, using a regular expression or search string.\n\n@param `searchValue` \u2014 A string or pattern to search for.\n\n@param `replaceValue` \u2014 A string containing the text to replace.";
	if (name == "includes") return "Returns true if searchString appears as a substring of the result of converting this object to a String, at one or more positions that are greater than or equal to position; otherwise, returns false.";
	if (name == "startsWith") return "Returns true if the sequence of elements of searchString converted to a String is the same as the corresponding elements of this object (converted to a String) starting at position. Otherwise returns false.";
	if (name == "endsWith") return "Returns true if the sequence of elements of searchString converted to a String is the same as the corresponding elements of this object (converted to a String) starting at endPosition - length(this). Otherwise returns false.";
	if (name == "repeat") return "Returns a String value that is made from count copies appended together. If count is 0, the empty string is returned.\n\n@param `count` \u2014 Number of copies to append.";
	if (name == "concat") return "Returns a string that contains the concatenation of two or more strings.";
	// Array methods (lib.es5.d.ts Array interface)
	if (name == "push") return "Appends new elements to the end of an array, and returns the new length of the array.\n\n@param `items` \u2014 New elements to add to the array.";
	if (name == "pop") return "Removes the last element from an array and returns it. If the array is empty, undefined is returned and the array is not modified.";
	if (name == "join") return "Adds all the elements of an array into a string, separated by the specified separator string.\n\n@param `separator` \u2014 A string used to separate one element of the array from the next.";
	if (name == "sort") return "Sorts an array in place. This method mutates the array and returns a reference to the same array.\n\n@param `compareFn` \u2014 Function used to determine the order of the elements.";
	if (name == "reverse") return "Reverses the elements in an array in place. This method mutates the array and returns a reference to the same array.";
	if (name == "map") return "Calls a defined callback function on each element of an array, and returns an array that contains the results.\n\n@param `callbackfn` \u2014 A function that accepts up to three arguments.";
	if (name == "filter") return "Returns the elements of an array that meet the condition specified in a callback function.\n\n@param `predicate` \u2014 A function that accepts up to three arguments.";
	if (name == "find") return "Returns the value of the first element in the array where predicate is true, and undefined otherwise.\n\n@param `predicate` \u2014 find calls predicate once for each element of the array.";
	if (name == "every") return "Determines whether all the members of an array satisfy the specified test.\n\n@param `predicate` \u2014 A function that accepts up to three arguments.";
	if (name == "some") return "Determines whether the specified callback function returns true for any element of an array.\n\n@param `predicate` \u2014 A function that accepts up to three arguments.";
	if (name == "reduce") return "Calls the specified callback function for all the elements in an array. The return value of the callback function is the accumulated result.\n\n@param `callbackfn` \u2014 A function that accepts up to four arguments.";
	if (name == "forEach") return "Performs the specified action for each element in an array.\n\n@param `callbackfn` \u2014 A function that accepts up to three arguments.";
	return "";
}

// ===== Doc Comment Extraction =====

// Extract the line content at a given 1-indexed line number.
// Returns "" if line is out of range.
function sgExtractLine(source: string, line: int32): string {
	if (line < 1) return "";
	return lineText(source, line);
}

// Strip leading whitespace from a string.
function sgTrimLeft(s: string): string {
	let i = 0;
	while (i < s.byteLength) {
		const ch = s.byteAt(i);
		if (ch != " ".code && ch != "\t".code) break;
		i = i + 1;
	}
	if (i == 0) return s;
	return s.byteSlice(i, s.byteLength);
}

// Extract /** JSDoc */ doc comment above a declaration at the given line (1-indexed).
// TypeScript convention only: /** ... */ block comments.
export function sgExtractDocComment(source: string, declLine: int32): string {
	if (declLine <= 1) return "";
	const lastCommentLine = declLine - 1;
	const lastRaw = sgExtractLine(source, lastCommentLine);
	const lastTrimmed = sgTrimLeft(lastRaw);
	if (sgFindSubstring(lastTrimmed, "*/") >= 0) {
		return sgExtractJsDocBlock(source, lastCommentLine);
	}
	return "";
}

// Extract a /** ... */ JSDoc block comment ending at `endLine` (1-indexed).
// Scans upward to find the opening /**, collects lines, strips * prefixes.
function sgExtractJsDocBlock(source: string, endLine: int32): string {
	// Scan upward to find the line with /**
	let startLine = endLine;
	while (startLine >= 1) {
		const raw = sgExtractLine(source, startLine);
		if (sgFindSubstring(raw, "/**") >= 0) break;
		startLine = startLine - 1;
	}
	if (startLine < 1) return "";
	// Single-line: /** Some doc */
	if (startLine == endLine) {
		const raw = sgTrimLeft(sgExtractLine(source, startLine));
		// Strip /** and */
		let s = raw;
		const openIdx = sgFindSubstring(s, "/**");
		if (openIdx >= 0) s = s.byteSlice(openIdx + 3, s.byteLength);
		const closeIdx = sgFindSubstring(s, "*/");
		if (closeIdx >= 0) s = s.byteSlice(0, closeIdx);
		return sgTrimLeft(sgTrimRight(s));
	}
	// Multi-line: collect from startLine+1 to endLine-1, plus partial first/last
	const lines: string[] = [];
	// First line: everything after /**
	const firstRaw = sgExtractLine(source, startLine);
	const openIdx = sgFindSubstring(firstRaw, "/**");
	if (openIdx >= 0) {
		const after = firstRaw.byteSlice(openIdx + 3, firstRaw.byteLength);
		const trimAfter = sgTrimLeft(sgTrimRight(after));
		if (trimAfter.length > 0) lines.push(trimAfter);
	}
	// Middle lines: strip leading * prefix
	let ln = startLine + 1;
	while (ln < endLine) {
		const raw = sgTrimLeft(sgExtractLine(source, ln));
		let content = raw;
		// Strip leading * (with optional space)
		if (content.byteLength > 0 && content.byteAt(0) == "*".code) {
			content = content.byteSlice(1, content.byteLength);
			if (content.byteLength > 0 && content.byteAt(0) == " ".code) {
				content = content.byteSlice(1, content.byteLength);
			}
		}
		lines.push(sgTrimRight(content));
		ln = ln + 1;
	}
	// Last line: everything before */
	const lastRaw = sgTrimLeft(sgExtractLine(source, endLine));
	// Strip */ first, then strip leading * prefix
	let lastContent = lastRaw;
	const closeIdx2 = sgFindSubstring(lastContent, "*/");
	if (closeIdx2 >= 0) lastContent = lastContent.byteSlice(0, closeIdx2);
	lastContent = sgTrimLeft(lastContent);
	if (lastContent.byteLength > 0 && lastContent.byteAt(0) == "*".code) {
		lastContent = lastContent.byteSlice(1, lastContent.byteLength);
		if (lastContent.byteLength > 0 && lastContent.byteAt(0) == " ".code) {
			lastContent = lastContent.byteSlice(1, lastContent.byteLength);
		}
	}
	lastContent = sgTrimRight(lastContent);
	if (lastContent.byteLength > 0) lines.push(lastContent);
	// Join lines
	let result = "";
	let i = 0;
	while (i < lines.length) {
		if (i > 0) result = result + "\n";
		result = result + lines[i];
		i = i + 1;
	}
	return result;
}

// Trim trailing whitespace
function sgTrimRight(s: string): string {
	let i = s.byteLength - 1;
	while (i >= 0) {
		const ch = s.byteAt(i);
		if (ch != " ".code && ch != "\t".code && ch != "\r".code) break;
		i = i - 1;
	}
	return s.byteSlice(0, i + 1);
}

// ===== Cross-Module Helpers =====

// Find which import provides `name`. Returns the import source specifier or "".
// Walks ProgramData.programStmts, checks ImportDecl.importNames for a match.
// Also checks inside ExportDecl wrappers (re-exports).
export function sgFindImportSource(program: Node, name: string): string {
	if (program == null) return "";
	if (program.kind != NodeKind.Program) return "";
	const data = program.data as ProgramData;
	for (let i = 0; i < data.programStmts.length; i = i + 1) {
		let stmt = data.programStmts[i];
		// Unwrap ExportDecl (re-exports)
		if (stmt.kind == NodeKind.ExportDecl) {
			const ed = stmt.data as ExportDeclData;
			stmt = ed.exportedDecl;
		}
		if (stmt.kind == NodeKind.ImportDecl) {
			const imp = stmt.data as ImportDeclData;
			for (let j = 0; j < imp.importNames.length; j = j + 1) {
				if (imp.importNames[j] == name) {
					return imp.importSource;
				}
			}
		}
	}
	return "";
}

// Find the ImportDecl node that imports from a given source path.
export function sgFindImportBySource(program: Node, importSource: string): Node {
	if (program == null || program.kind != NodeKind.Program) return null as unknown as Node;
	const data = program.data as ProgramData;
	for (let i = 0; i < data.programStmts.length; i = i + 1) {
		let stmt = data.programStmts[i];
		if (stmt.kind == NodeKind.ExportDecl) {
			const ed = stmt.data as ExportDeclData;
			stmt = ed.exportedDecl;
		}
		if (stmt.kind == NodeKind.ImportDecl) {
			const imp = stmt.data as ImportDeclData;
			if (imp.importSource == importSource) return stmt;
		}
	}
	return null as unknown as Node;
}

// Compute the text edit needed to add a symbol to imports.
// Returns: { kind: 0=add-to-existing/1=new-import, line, col, endCol, newText }
export interface SgImportEdit {
	kind: number;
	line: int32;
	col: int32;
	endCol: int32;
	newText: string;
}

export function sgComputeImportEdit(program: Node, source: string, symbolName: string, importSource: string): SgImportEdit {
	// Check if an import from this module already exists
	const existing = sgFindImportBySource(program, importSource);
	if (existing != null) {
		// Add to existing import: find the closing } on the import line
		const imp = existing.data as ImportDeclData;
		const importLine = existing.location.line;
		// Find the } in source text on this line
		const lineOffset = sgGetLineOffset(source, importLine);
		let bracePos = lineOffset;
		while (bracePos < source.byteLength && source.byteAt(bracePos) != "}".code) {
			bracePos = bracePos + 1;
		}
		if (bracePos < source.byteLength) {
			// Insert ", symbolName" before the space+} at end of import names
			// e.g., "import { BuildConfig }" → insert ", FmtConfig" before " }"
			let insertPos = bracePos;
			// Skip back over whitespace before }
			while (insertPos > lineOffset && source.byteAt(insertPos - 1) == " ".code) {
				insertPos = insertPos - 1;
			}
			// Skip back over trailing comma: { CpuInfo, } → insert after "CpuInfo"
			if (insertPos > lineOffset && source.byteAt(insertPos - 1) == ",".code) {
				insertPos = insertPos - 1;
			}
			const col = insertPos - lineOffset;
			const insertText = imp.importNames.length > 0 ? ", " + symbolName : symbolName;
			return { kind: 0, line: importLine - 1, col, endCol: col, newText: insertText };
		}
	}
	// New import: find last import line, insert after it
	let lastImportLine = 0;
	if (program.kind == NodeKind.Program) {
		const pd = program.data as ProgramData;
		for (let i = 0; i < pd.programStmts.length; i = i + 1) {
			let stmt = pd.programStmts[i];
			if (stmt.kind == NodeKind.ExportDecl) {
				const ed = stmt.data as ExportDeclData;
				stmt = ed.exportedDecl;
			}
			if (stmt.kind == NodeKind.ImportDecl) {
				if (stmt.location.line > lastImportLine) lastImportLine = stmt.location.line;
			}
		}
	}
	const insertLine = lastImportLine; // 0-based for LSP (lastImportLine is 1-based, insert after it = same 0-based index)
	const newText = `import { ${symbolName} } from "${importSource}";\n`;
	return { kind: 1, line: insertLine, col: 0, endCol: 0, newText };
}

// Helper: get declaration name from a top-level node.
function sgGetDeclName(node: Node): string {
	if (node.kind == NodeKind.FunctionDecl) {
		const d = node.data as FunctionDeclData;
		return d.fnName;
	}
	if (node.kind == NodeKind.VariableDecl) {
		const d = node.data as VariableDeclData;
		return d.declName;
	}
	if (node.kind == NodeKind.InterfaceDecl || node.kind == NodeKind.StructDecl) {
		const d = node.data as InterfaceDeclData;
		return d.interfaceName;
	}
	if (node.kind == NodeKind.EnumDecl) {
		const d = node.data as EnumDeclData;
		return d.enumName;
	}
	if (node.kind == NodeKind.TypeAliasDecl) {
		const d = node.data as TypeAliasDeclData;
		return d.aliasName;
	}
	if (node.kind == NodeKind.ClassDecl) {
		const d = node.data as ClassDeclData;
		return d.className;
	}
	if (node.kind == NodeKind.ActorDecl) {
		const d = node.data as ActorDeclData;
		return d.actorName;
	}
	return "";
}

// Find the declaration location of `name` in a program AST.
// Walks top-level stmts (including inside ExportDecl) for matching declarations.
// Returns { line: 0, column: 0 } if not found.
export function sgFindExportedDecl(program: Node, name: string): SourceLocation {
	const notFound = makeLoc(0, 0);
	if (program == null) return notFound;
	if (program.kind != NodeKind.Program) return notFound;
	const data = program.data as ProgramData;
	for (let i = 0; i < data.programStmts.length; i = i + 1) {
		let stmt = data.programStmts[i];
		let inner = stmt;
		// Unwrap ExportDecl
		if (stmt.kind == NodeKind.ExportDecl) {
			const ed = stmt.data as ExportDeclData;
			inner = ed.exportedDecl;
		}
		const declName = sgGetDeclName(inner);
		if (declName == name) {
			return inner.location;
		}
	}
	return notFound;
}


// ===== sgCollectDiagnostics — wrap checker errors =====

export function sgCollectDiagnostics(ctx: CheckerContext): SgDiagnostic[] {
	const result: SgDiagnostic[] = [];
	for (let i = 0; i < ctx.errors.length; i = i + 1) {
		const err = ctx.errors[i];
		// Map Severity enum to LSP DiagnosticSeverity (1=Error, 2=Warning, 3=Info, 4=Hint)
		const lspSeverity = (err.severity as number) + 1;
		const diag: SgDiagnostic = {
			message: err.message,
			line: err.line > 0 ? err.line : 1,
			column: err.column,
			endLine: err.endLine,
			endColumn: err.endColumn,
			severity: lspSeverity,
			tags: err.tags,
		};
		result.push(diag);
	}
	return result;
}

// ===== Completion Helpers =====

export function sgIsIdentByte(c: int32): boolean {
	if (c == "_".code) return true;
	if (c >= "a".code && c <= "z".code) return true;
	if (c >= "A".code && c <= "Z".code) return true;
	if (c >= "0".code && c <= "9".code) return true;
	return false;
}

export function sgGetLineOffset(source: string, line: int32): int32 {
	return lineOffset(source, line);
}

// Extract full line text for a 1-based line number.
function sgGetLineText(source: string, line: int32): string {
	return lineText(source, line);
}

function sgIsTypeKind(kind: SymbolKind): boolean {
	return kind == SymbolKind.Interface || kind == SymbolKind.Class
		|| kind == SymbolKind.Enum || kind == SymbolKind.TypeAlias;
}

// ===== Completion Ranking =====

function sgToLowerByte(c: int32): int32 {
	if (c >= "A".code && c <= "Z".code) return c + 32;
	return c;
}

function sgCaseEqualByte(a: int32, b: int32): boolean {
	return sgToLowerByte(a) == sgToLowerByte(b);
}

function sgCaseEqualStr(a: string, b: string): boolean {
	if (a.byteLength != b.byteLength) return false;
	for (let i = 0; i < a.byteLength; i = i + 1) {
		if (!sgCaseEqualByte(a.byteAt(i), b.byteAt(i))) return false;
	}
	return true;
}

// Returns 0=None, 1=Substr, 2=Prefix
function sgPrefixMatch(prefix: string, name: string): number {
	if (prefix.byteLength == 0) return 2;
	if (prefix.byteLength > name.byteLength) return 0;
	// Check prefix match (case-insensitive)
	let isPrefix = true;
	for (let k = 0; k < prefix.byteLength; k = k + 1) {
		if (!sgCaseEqualByte(prefix.byteAt(k), name.byteAt(k))) {
			isPrefix = false;
			break;
		}
	}
	if (isPrefix) return 2;
	// Check substring match (case-insensitive)
	for (let start = 1; start + prefix.byteLength <= name.byteLength; start = start + 1) {
		let matched = true;
		for (let m = 0; m < prefix.byteLength; m = m + 1) {
			if (!sgCaseEqualByte(prefix.byteAt(m), name.byteAt(start + m))) {
				matched = false;
				break;
			}
		}
		if (matched) return 1;
	}
	return 0;
}

function sgUsageCounts(ctx: CheckerContext): HashMap<Symbol, int32> {
	const counts = new HashMap<Symbol, int32>();
	if (ctx.symRecords == null) return counts;
	for (const record of sortedRecords(ctx)) {
		if (record.sym != null) counts.set(record.sym, (counts.get(record.sym) ?? 0) + 1);
	}
	return counts;
}

function sgCompareSuggestions(a: SgSuggest, b: SgSuggest): number {
	// Higher prefixScore first
	if (a.prefixScore != b.prefixScore) return b.prefixScore - a.prefixScore;
	// contextFit true first
	const aFit = a.contextFit ? 1 : 0;
	const bFit = b.contextFit ? 1 : 0;
	if (aFit != bFit) return bFit - aFit;
	// Higher usage count first (more used = more relevant)
	if (a.usageCount != b.usageCount) return b.usageCount - a.usageCount;
	// Lower scopeDepth first (closer scope)
	if (a.scopeDepth != b.scopeDepth) return a.scopeDepth - b.scopeDepth;
	// Shorter name tiebreaker (more concise = likely more relevant)
	if (a.name.length != b.name.length) return a.name.length - b.name.length;
	return 0;
}

function sgSortSuggestions(list: SgSuggest[]): void {
	for (let i = 1; i < list.length; i = i + 1) {
		const current = list[i];
		let j = i - 1;
		while (j >= 0 && sgCompareSuggestions(list[j], current) > 0) {
			list[j + 1] = list[j];
			j = j - 1;
		}
		list[j + 1] = current;
	}
}

export function sgFilterUnprefixedCandidates(candidates: SgSuggest[], prefix: string): SgSuggest[] {
	if (prefix == "") return candidates;
	const result: SgSuggest[] = [];
	for (const candidate of candidates) {
		const prefixScore = sgPrefixMatch(prefix, candidate.name);
		if (prefixScore > 0) result.push({ ...candidate, prefixScore });
	}
	sgSortSuggestions(result);
	return result;
}

// ===== AST-Based Completion Context Detection =====
// Walks the parsed AST to determine completion context by node kind.
// Aligned with reference (MemberExpr/ObjectLiteral and classify_name_ref patterns).

// Find the innermost AST node at or before the given 1-based line:col.
// Walks depth-first; among matches, prefers the one with largest column (closest to cursor).
export function findNodeAtPosition(root: Node, line: int32, col: int32): Node | null {
	if (root == null) return null;
	let best: Node | null = null;
	if (root.location.line == line && root.location.column <= col) {
		best = root;
	}
	forEachChild(root, (child: Node): void => {
		const found = findNodeAtPosition(child, line, col);
		if (found != null) {
			if (best == null || found.location.column >= best.location.column) {
				best = found;
			}
		}
	});
	return best;
}

// Find the innermost ObjectLiteral node containing the cursor position.
// Returns null if cursor is not inside any ObjectLiteral.
// Uses subtree check: an ObjectLiteral "contains" the cursor only if the cursor's
// deepest node is inside that ObjectLiteral's subtree (prevents false positives
// on closed ObjectLiterals from earlier lines).
export function findEnclosingObjectLiteral(root: Node, line: int32, col: int32): Node | null {
	if (root == null) return null;
	let result: Node | null = null;
	if (root.kind == NodeKind.ObjectLiteral) {
		// Same-line check: cursor is on ObjectLiteral's opening line
		if (root.location.line == line && root.location.column <= col) {
			result = root;
		}
		// Multi-line check: ObjectLiteral starts before cursor line.
		// Only match if a descendant of this ObjectLiteral is on or past the cursor line.
		if (root.location.line < line && sgSubtreeTouchesLine(root, line)) {
			result = root;
		}
	}
	// Check children — a deeper ObjectLiteral wins
	forEachChild(root, (child: Node): void => {
		const found = findEnclosingObjectLiteral(child, line, col);
		if (found != null) {
			result = found;
		}
	});
	return result;
}

// Check if the subtree of node spans across the target line.
// Returns true if any descendant is ON or PAST the target line.
// This handles empty lines inside multi-line constructs (e.g. ObjectLiteral with blank lines).
function sgSubtreeTouchesLine(node: Node, targetLine: int32): boolean {
	if (node == null) return false;
	let touches = false;
	forEachChild(node, (child: Node): void => {
		if (!touches) {
			if (child.location.line >= targetLine) {
				// Child is on or past target line — the parent spans across it
				touches = true;
			} else {
				// Child is before target — check its subtree
				if (sgSubtreeTouchesLine(child, targetLine)) {
					touches = true;
				}
			}
		}
	});
	return touches;
}

// ===== AST-Based Signature Help (CallExpr callee + child count for active param) =====

// The innermost call whose argument list still holds the cursor; none past its own `)`. A call the
// parser closed without a `)` (an unfinished call) still holds a cursor after its last token.
function findSignatureCall(root: Node, source: string, line: int32, col: int32): Node | null {
	const innermost = findEnclosingCallExpr(root, line, col, false);
	if (innermost == null || !sgClosedBefore(innermost, line, col)) return innermost;
	const open = findEnclosingCallExpr(root, line, col, true);
	if (open != null) return open;
	return sgEndsWithCloseParen(innermost, source) ? null : innermost;
}

function sgEndsWithCloseParen(call: Node, source: string): boolean {
	const end = call.location;
	return end.endLine > 0 && end.endColumn > 1 && source.byteAt(sgGetLineOffset(source, end.endLine) + end.endColumn - 2) == ")".code;
}

// Find the innermost CallExpr enclosing the cursor position.
// Mirrors findEnclosingObjectLiteral pattern. Deepest (innermost) call wins.
function findEnclosingCallExpr(root: Node, line: int32, col: int32, openOnly: boolean): Node | null {
	if (root == null) return null;
	let result: Node | null = null;
	if (root.kind == NodeKind.CallExpr && !(openOnly && sgClosedBefore(root, line, col))) {
		// Same-line: CallExpr location is at '(' token
		if (root.location.line == line && root.location.column <= col) {
			result = root;
		}
		// Multi-line: CallExpr starts before cursor line, has descendant on cursor line
		if (root.location.line < line && sgSubtreeTouchesLine(root, line)) {
			result = root;
		}
	}
	// Recurse — deepest (innermost) CallExpr wins
	forEachChild(root, (child: Node): void => {
		const found = findEnclosingCallExpr(child, line, col, openOnly);
		if (found != null) {
			result = found;
		}
	});
	return result;
}

// A call whose `)` the cursor (0-based col) has passed no longer holds it; a call with no
// stamped end is still open.
function sgClosedBefore(call: Node, line: int32, col: int32): boolean {
	const end = call.location;
	if (end.endLine == 0) return false;
	return end.endLine < line || (end.endLine == line && end.endColumn <= col + 1);
}

// Extract callee name from CallExpr AST node.
// Reference: CallExpr.callee → Identifier or MemberExpr.property.
function sgGetCalleeFromNode(callNode: Node): string {
	const d = callNode.data as CallExprData;
	if (d.callee == null) return "";
	if (d.callee.kind == NodeKind.Identifier) {
		return (d.callee.data as IdentifierData).name;
	}
	if (d.callee.kind == NodeKind.MemberExpr) {
		return (d.callee.data as MemberExprData).property;
	}
	return "";
}

// Extract receiver name for method calls (e.g. "console" from console.log()).
// Reference: MemberExpr.object.
function sgGetReceiverFromNode(callNode: Node): string {
	const d = callNode.data as CallExprData;
	if (d.callee == null || d.callee.kind != NodeKind.MemberExpr) return "";
	const md = d.callee.data as MemberExprData;
	if (md.object == null) return "";
	if (md.object.kind == NodeKind.Identifier) {
		return (md.object.data as IdentifierData).name;
	}
	return "";
}

// The active parameter is the number of argument separators between the `(` and the cursor, as a
// token list counts its commas: the cursor inside or at the end of an argument is still on it.
function sgGetActiveParamFromNode(callNode: Node, source: string, line: int32, col: int32): number {
	const d = callNode.data as CallExprData;
	const cursor = sgGetLineOffset(source, line) + col;
	let activeParam = 0;
	for (const arg of d.arguments) {
		const end = arg.location;
		if (end.endLine == 0) break;
		const from = sgGetLineOffset(source, end.endLine) + end.endColumn - 1;
		if (!sgCommaBetween(source, from, cursor)) break;
		activeParam = activeParam + 1;
	}
	return activeParam;
}

function sgCommaBetween(source: string, from: int32, to: int32): boolean {
	let at = from;
	while (at < to) {
		const ch = source.byteAt(at);
		if (ch == ",".code) return true;
		if (ch == "/".code && at + 1 < to && source.byteAt(at + 1) == "*".code) {
			const close = source.indexOf("*/", at + 2);
			if (close < 0) return false;
			at = close + 2;
		} else if (ch == "/".code && at + 1 < to && source.byteAt(at + 1) == "/".code) {
			const newline = source.indexOf("\n", at);
			if (newline < 0) return false;
			at = newline + 1;
		} else {
			at = at + 1;
		}
	}
	return false;
}

// Unified signature context: AST-based with text-based fallback.
// `callNode` is the CallExpr AST node (null if fallback path) — used to pick
// the matching overload signature based on already-typed arguments.
export interface SgSignatureContext {
	calleeName: string;
	receiverName: string;
	activeParam: number;
	callNode: Node | null;
}

export function sgGetSignatureContext(program: Node | null, source: string, line: int32, col: int32): SgSignatureContext {
	// Primary: AST-based
	const callNode = program != null ? findSignatureCall(program, source, line, col) : null;
	if (callNode != null) {
		return {
			calleeName: sgGetCalleeFromNode(callNode),
			receiverName: sgGetReceiverFromNode(callNode),
			activeParam: sgGetActiveParamFromNode(callNode, source, line, col),
			callNode,
		};
	}
	// Fallback: text-based (handles incomplete source where parser couldn't produce CallExpr)
	return {
		calleeName: sgGetCalleeAtCursor(source, line, col),
		receiverName: sgGetReceiverAtCursor(source, line, col),
		activeParam: sgCountActiveParam(source, line, col),
		callNode: null,
	};
}

// Pick the overload signature that best matches the arguments already typed.
// Walks each typed arg's nodeType, compares against each candidate's param type,
// scores by number of exact matches. Returns 0 (primary) if no callNode or no
// args typed yet. Used by the LSP to set `activeSignature` for signature help.
export function sgPickActiveOverload(callNode: Node | null, sym: Symbol): int32 {
	if (callNode == null || sym == null) return 0;
	if (sym.overloads == null || sym.overloads.length == 0) return 0;
	const d = callNode.data as CallExprData;
	if (d.arguments.length == 0) return 0;
	// Build candidates: [primary, ...overloads]
	const candidates: Type[] = [sym.symbolType];
	for (const o of sym.overloads) candidates.push(o.symbolType);
	// Score each candidate: count exact matches on already-typed args
	let bestIdx = 0;
	let bestScore = -1;
	for (let ci = 0; ci < candidates.length; ci = ci + 1) {
		const ct = candidates[ci];
		if (ct == null || ct.kind != TypeKind.Function) continue;
		if (ct.typeChildren == null) continue;
		let score = 0;
		let mismatch = false;
		for (let ai = 0; ai < d.arguments.length; ai = ai + 1) {
			if (ai >= ct.typeChildren.length) break;
			const arg = d.arguments[ai];
			if (arg == null) continue;
			let argType = arg.nodeType;
			// Narrow direct enum-member access to its EnumLiteral form — parity
			// with checkCallExpr's overload scoring (so NodeKind.StringLiteral
			// at a call site matches the StringLiteral-specific sig).
			if (argType != null && argType.kind == TypeKind.Enum
					&& arg.resolvedSym != null
					&& arg.resolvedSym.symbolKind == SymbolKind.EnumMember
					&& arg.resolvedSym.symbolType != null
					&& arg.resolvedSym.symbolType.kind == TypeKind.EnumLiteral) {
				argType = arg.resolvedSym.symbolType;
			}
			if (argType == null || isUnresolvedType(argType)) continue;
			const paramType = ct.typeChildren[ai];
			if (paramType == null) continue;
			// Exact match on EnumLiteral (both sides same enum + same member)
			if (paramType.kind == TypeKind.EnumLiteral && argType.kind == TypeKind.EnumLiteral) {
				if (paramType.typeName == argType.typeName
						&& paramType.typeNames.length > 0 && argType.typeNames.length > 0
						&& paramType.typeNames[0] == argType.typeNames[0]) {
					score = score + 2; // exact enum literal match — strong signal
				} else {
					mismatch = true;
					break;
				}
			} else if (paramType.kind == argType.kind) {
				score = score + 1;
			}
		}
		if (mismatch) continue;
		if (score > bestScore) {
			bestScore = score;
			bestIdx = ci;
		}
	}
	return bestIdx;
}

// Find the ObjectLiteral nesting path from cursor to root.
// For `{ fmt: { | } }`, returns ["fmt"] (the key whose value is the inner ObjectLiteral).
// Walks from cursor's enclosing ObjectLiteral outward through parent ObjectLiterals.
export function sgObjectFieldPathAST(root: Node, line: int32, col: int32): string[] {
	const path: string[] = [];
	// Collect all ObjectLiteral ancestors containing cursor, deepest first
	sgCollectObjLiteralChain(root, line, col, path);
	return path;
}

// Recursively find ObjectLiteral nesting chain. For each nested ObjectLiteral
// that is a property value of an outer ObjectLiteral, record the parent's key name.
function sgCollectObjLiteralChain(node: Node, line: int32, col: int32, path: string[]): boolean {
	if (node == null) return false;
	if (node.kind == NodeKind.ObjectLiteral) {
		const d = node.data as ObjectLiteralData;
		// Check each property value — if cursor is inside a nested ObjectLiteral value,
		// record the key name for this level
		for (let i = 0; i < d.properties.length; i = i + 1) {
			const propVal = d.properties[i];
			if (propVal != null && propVal.kind == NodeKind.ObjectLiteral) {
				if (sgCollectObjLiteralChain(propVal, line, col, path)) {
					// Cursor is inside this nested ObjectLiteral — add parent key
					if (i < d.keys.length) {
						path.push(d.keys[i]);
					}
					return true;
				}
			} else if (propVal != null) {
				// Non-ObjectLiteral property — recurse for deeper nesting
				if (sgCollectObjLiteralChain(propVal, line, col, path)) {
					return true;
				}
			}
		}
		// Cursor is directly inside this ObjectLiteral (not in a nested one)
		if (node.location.line < line || (node.location.line == line && node.location.column <= col)) {
			return true;
		}
	}
	// Recurse into non-ObjectLiteral children
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && sgCollectObjLiteralChain(child, line, col, path)) {
			found = true;
		}
	});
	return found;
}

// ===== AST-Based Import Detection =====
// Reference: findImportStmtOnLine + extractImportContextFromAst

// Find an ImportDecl node that spans the given line. Handles multi-line imports
// by checking if cursor line is between this import and the next statement.
function findImportDeclOnLine(program: Node, line: int32): Node | null {
	if (program == null) return null;
	let found: Node | null = null;
	if (program.kind == NodeKind.Program && program.data != null) {
		const d = program.data as ProgramData;
		if (d.programStmts == null) return null;
		for (let i = 0; i < d.programStmts.length; i = i + 1) {
			const stmt = d.programStmts[i];
			const imp = importNodeFrom(stmt);
			if (imp == null) continue;
			if (imp.location.line == line) return imp;
			// Multi-line imports: only extend to subsequent lines if the import
			// is still being written (no importSource yet = incomplete import).
			// Complete imports (have "from ...") don't extend beyond their line.
			const impData = imp.data as ImportDeclData;
			if (impData.importSource == "" && imp.location.line < line) {
				if (i + 1 < d.programStmts.length) {
					const nextLine = d.programStmts[i + 1].location.line;
					if (line < nextLine) return imp;
				}
			}
		}
	} else {
		let prevImp: Node | null = null;
		let prevLine = 0;
		forEachChild(program, (child: Node): void => {
			if (found != null) return;
			// If we had a pending import and this child starts after cursor → import spans cursor
			if (prevImp != null && child.location.line > line) {
				found = prevImp;
				return;
			}
			prevImp = null;
			const imp = importNodeFrom(child);
			if (imp != null) {
				if (imp.location.line == line) { found = imp; return; }
				if (imp.location.line < line) { prevImp = imp; }
			}
		});
		// If last statement was an import that started before cursor
		if (found == null && prevImp != null) found = prevImp;
	}
	return found;
}

// Extract ImportDecl from a statement (handles ExportDecl wrapping).
function importNodeFrom(stmt: Node): Node {
	if (stmt.kind == NodeKind.ImportDecl) return stmt;
	if (stmt.kind == NodeKind.ExportDecl) {
		const ed = stmt.data as ExportDeclData;
		if (ed.exportedDecl != null && ed.exportedDecl.kind == NodeKind.ImportDecl) return ed.exportedDecl;
	}
	return null as unknown as Node;
}

// Determine import context from AST ImportDecl node.
// Returns: "names" if cursor is in the names region, "path" if in the source string.
// Reference: extractImportContextFromAst checks child node positions.
function importContextFromAST(importNode: Node, col: int32): string {
	const d = importNode.data as ImportDeclData;
	// Side-effect import: `import "module"` — only path, no names.
	if (d.importNames.length == 0 && d.importSource == "") return "path";
	// Use the importSource string length + nameLocations to determine context.
	// The AST gives us: importNames, importAliases, importSource, nameLocations.
	// Strategy: if importSource exists, compute where it starts in the line.
	// The source string position = nodeCol + everything before it.
	// Simpler: use nameLocations for "names" region, importSource for "path" region.
	if (d.importSource != "") {
		// The path string occupies the last part of the import statement.
		// Its 1-based end column = importNode endColumn (approximately).
		// The names region is between the first nameLocation and closing `}`.
		if (d.nameLocations.length > 0) {
			const firstNameCol = d.nameLocations[0].column;
			const lastIdx = d.nameLocations.length - 1;
			const lastNameEnd = d.nameLocations[lastIdx].column + d.importNames[lastIdx].length;
			// Cursor is in names region if between first name and `} from "` boundary
			if (col >= firstNameCol - 1 && col <= lastNameEnd + 3) return "names";
			// Past the names + `} from "` → path
			if (col > lastNameEnd + 8) return "path";
			return "names";
		}
		// No nameLocations (empty braces): cursor is in `{ }` or in `"path"`.
		// `{` starts at importNode.column + 7 (after "import ").
		// For empty/space-only braces, content is at most a few chars.
		// Wider braces with actual names would have nameLocations.
		const braceOpen = importNode.location.column + 7;
		if (col >= braceOpen && col <= braceOpen + 4) return "names";
		return "path";
	}
	return "names";
}

// ===== AST-Based Type Annotation Detection =====
// Reference: declaration type-position check + inTypeContext flag.
// We check if cursor is on a typeExpr or typeExprs node of any declaration.

function isInTypeAnnotation(program: Node, line: int32, col: int32): boolean {
	let found = false;
	forEachChild(program, (child: Node): void => {
		if (found) return;
		if (sgCheckTypeExprAt(child, line, col)) {
			found = true;
			return;
		}
		if (isInTypeAnnotation(child, line, col)) {
			found = true;
		}
	});
	return found;
}

function sgTypeExprContains(te: Node, line: int32, col: int32): boolean {
	const loc = te.location;
	return (line == loc.line && col == loc.column)
		|| ((line > loc.line || (line == loc.line && col >= loc.column))
			&& (line < loc.endLine || (line == loc.endLine && col < loc.endColumn)));
}

// Check if a node's typeExpr or typeExprs contains the cursor position.
function sgCheckTypeExprAt(node: Node, line: int32, col: int32): boolean {
	if (node.typeExpr != null && sgTypeExprContains(node.typeExpr, line, col)) {
		return true;
	}
	if (node.typeExprs != null) {
		for (const te of node.typeExprs!) {
			if (te != null && sgTypeExprContains(te, line, col)) return true;
		}
	}
	return false;
}

function sgTypeContextAt(
	program: Node, source: string, line: int32, col: int32,
): boolean {
	if (isInTypeAnnotation(program, line, col)) return true;
	if (source == "") return false;
	const tokens = lex(source);
	if (!tokens.ok) return false;
	let previous: Token | null = null;
	let next: Token | null = null;
	for (const token of tokens.value) {
		if (token.kind == TokenKind.Comment) continue;
		if (token.line > line || (token.line == line && token.column >= col)) {
			next = token;
			break;
		}
		previous = token;
	}
	if (previous == null) return false;
	if (isInTypeAnnotation(program, previous.line, previous.column)) return true;
	return (previous.kind == TokenKind.Colon || previous.kind == TokenKind.Assign)
		&& next != null && isInTypeAnnotation(program, next.line, next.column);
}

// The string literal whose quotes enclose the cursor (1-based `col` is the character after it).
export function findStringLiteralAt(root: Node, line: int32, col: int32): Node | null {
	if (root == null) return null;
	if (root.kind == NodeKind.StringLiteral && root.location.line == line) {
		const start = root.location.column;
		if (col > start && col <= start + 1 + (root.data as StringLiteralData).value.byteLength) return root;
	}
	let found: Node | null = null;
	forEachChild(root, (child: Node): void => {
		if (found == null) found = findStringLiteralAt(child, line, col);
	});
	return found;
}

// The literals the string under the cursor may take, from the contextual type the
// checker recorded at its opening quote (the latest record wins, an explicit
// comparison or overload context over an earlier expected type).
export function sgStringLiteralValues(ctx: CheckerContext, program: Node, line: int32, col: int32): string[] {
	const values: string[] = [];
	const lit = findStringLiteralAt(program, line, col);
	if (lit == null || ctx.symRecords == null) return values;
	let context: Type | null = null;
	for (const rec of ctx.symRecords) {
		if (isLiteralContextRecord(rec) && rec.line == lit.location.line && rec.col == lit.location.column) context = rec.symType;
	}
	stringLiteralValues(context, values);
	return values;
}

function isLiteralContextRecord(rec: SgSymRecord): boolean {
	return rec.sym == null && rec.kind == SymbolKind.Temp && rec.symType != null;
}

// - ImportDecl → ImportName / ImportPath
// - MemberExpr → MemberAccess
// - ObjectLiteral → ObjectField
// - typeExpr/typeExprs → TypeAnnotation

export function sgDetectCompletionContext(
	program: Node, line: int32, col: int32, source: string = "",
): SgCompletionKind {
	// Import detection: find ImportDecl on cursor line (ref: findImportStmtOnLine)
	const importNode = findImportDeclOnLine(program, line);
	if (importNode != null) {
		const ctx = importContextFromAST(importNode, col);
		if (ctx == "names") return SgCompletionKind.ImportName;
		return SgCompletionKind.ImportPath;
	}

	if (findStringLiteralAt(program, line, col) != null) return SgCompletionKind.StringLiteral;

	// MemberExpr at cursor → member access
	const node = findNodeAtPosition(program, line, col);
	if (node != null && node.kind == NodeKind.MemberExpr) {
		return SgCompletionKind.MemberAccess;
	}

	// ObjectLiteral → field completion
	const objNode = findEnclosingObjectLiteral(program, line, col);
	if (objNode != null) {
		return SgCompletionKind.ObjectField;
	}

	// TypeAnnotation: cursor on a typeExpr/typeExprs node (ref: declaration type-position)
	if (sgTypeContextAt(program, source, line, col)) {
		return SgCompletionKind.TypeAnnotation;
	}

	return SgCompletionKind.Identifier;
}

// ===== AST-Based Import Data Extraction =====
// All import data comes from ImportDeclData — no text scanning.

// Extract the import source path from the ImportDecl AST node on cursor line.
// `import { ... } from "std/build"` → "std/build"
export function sgExtractImportSource(program: Node, line: int32): string {
	const importNode = findImportDeclOnLine(program, line);
	if (importNode == null) return "";
	const d = importNode.data as ImportDeclData;
	return d.importSource;
}

// Extract partial import path (what user has typed so far) for path completion.
// For incomplete source like `from "std/bu|"` — the parser may not have the full string,
// so we use source text to get the partial text between opening quote and cursor.
// This is the ONE place where source text is needed: the parser only stores completed strings.
export function sgExtractImportPath(source: string, line: int32, col: int32): string {
	const lineText = sgGetLineText(source, line);
	// Find opening quote on the line (after `from ` or `import `)
	let fromIdx = sgFindPattern(lineText, "from ");
	if (fromIdx < 0) fromIdx = sgFindPattern(lineText, "import ");
	if (fromIdx < 0) return "";
	let qi = fromIdx;
	while (qi < lineText.byteLength && lineText.byteAt(qi) != "\"".code) qi = qi + 1;
	if (qi >= lineText.byteLength) return "";
	const openQuote = qi;
	const cursorCol0 = col - 1;
	if (cursorCol0 <= openQuote) return "";
	return lineText.byteSlice(openQuote + 1, cursorCol0);
}

// Extract existing imported names from ImportDecl AST node.
// Reference: reads ImportDecl children directly.
export function sgExtractExistingImportNames(program: Node, line: int32, col: int32): string[] {
	const importNode = findImportDeclOnLine(program, line);
	if (importNode == null) return [];
	const d = importNode.data as ImportDeclData;
	// Exclude the name at the cursor position (the one being edited)
	const result: string[] = [];
	for (let i = 0; i < d.importNames.length; i = i + 1) {
		if (i < d.nameLocations.length) {
			const nameLoc = d.nameLocations[i];
			const nameLen = d.importNames[i].length;
			// If cursor is within this name's span, skip it (user is editing this name)
			if (nameLoc.line == line && col >= nameLoc.column && col <= nameLoc.column + nameLen) {
				continue;
			}
		}
		result.push(d.importNames[i]);
	}
	return result;
}

// Extract the prefix being typed at cursor using sgGetPrefix (reuse existing function).
// For import names: `import { re| }` → prefix is "re" — same as any identifier prefix.

// Simple substring search (no indexOf on strings in MetaScript).
function sgFindPattern(text: string, pattern: string): int32 {
	if (pattern.byteLength > text.byteLength) return -1;
	let i = 0;
	while (i <= text.byteLength - pattern.byteLength) {
		let match = true;
		let j = 0;
		while (j < pattern.byteLength) {
			if (text.byteAt(i + j) != pattern.byteAt(j)) {
				match = false;
				j = pattern.byteLength; // break
			}
			j = j + 1;
		}
		if (match) return i;
		i = i + 1;
	}
	return -1;
}

// Complete object literal fields: given a struct type and nesting path,
// walk to the nested type and suggest its fields.
export function sgCompleteObjectFields(ctx: CheckerContext, prefix: string, rootType: Type, fieldPath: string[], existingKeys: string[]): SgSuggest[] {
	const result: SgSuggest[] = [];
	// Walk the nesting path to find the target struct type
	let t = rootType;
	if (t != null && (t.kind == TypeKind.Ref || t.kind == TypeKind.Ptr)) {
		t = unwrapRef(t);
	}
	for (let pi = 0; pi < fieldPath.length; pi = pi + 1) {
		if (t == null || t.kind != TypeKind.Struct) return result;
		const fieldName = fieldPath[pi];
		let found = false;
		if (t.typeNames != null) {
			let ni = 0;
			while (ni < t.typeNames.length) {
				if (t.typeNames[ni] == fieldName) {
					if (ni < t.typeChildren.length) {
						t = t.typeChildren[ni];
						if (t != null && (t.kind == TypeKind.Ref || t.kind == TypeKind.Ptr)) {
							t = unwrapRef(t);
						}
						found = true;
					}
					break;
				}
				ni = ni + 1;
			}
		}
		if (!found) return result;
	}
	if (t == null || t.kind != TypeKind.Struct || t.typeNames == null) return result;
	// Suggest fields from the struct type, excluding already-specified keys
	for (let fi = 0; fi < t.typeNames.length; fi = fi + 1) {
		const fname = t.typeNames[fi];
		let already = false;
		for (let ei = 0; ei < existingKeys.length; ei = ei + 1) {
			if (existingKeys[ei] == fname) { already = true; }
		}
		if (already) continue;
		const ps = sgPrefixMatch(prefix, fname);
		if (ps > 0) {
			const ft = fi < t.typeChildren.length ? t.typeChildren[fi] : noneType();
			const loc = makeLoc(0, 0);
			const item: SgSuggest = {
				sym: null, name: fname, kind: SymbolKind.Property, symType: ft,
				location: loc, modulePath: "", containerName: "",
				prefixScore: ps, scopeDepth: 0, sortText: "", contextFit: true,
				isExported: false, isMutable: false, usageCount: 0,
			};
			result.push(item);
		}
	}
	return result;
}

// ===== JSX tag and attribute completion =====

// The opening tag holding the cursor: on its tag name (the tag is being typed) or among its
// attributes, outside any attribute value. `editing` is the attribute whose name the cursor is in.
export interface SgJsxSite {
	element: Node;
	onTag: boolean;
	afterTagDot: boolean; // past a `.` of a member tag `<Ui.Ca`: TS completes `Ui`'s members there
	editing: Node | null;
}

export function sgJsxSiteAt(program: Node, source: string, line: int32, col: int32): SgJsxSite | null {
	const cursor = sgGetLineOffset(source, line) + col - 1;
	let site: SgJsxSite | null = null;
	const visit = (node: Node): void => {
		if (site != null || node.location.line > line) return;
		if (node.kind == NodeKind.JSXElement && node.typeExpr != null) site = jsxOpeningSite(node, source, cursor);
		forEachChild(node, visit);
	};
	visit(program);
	return site;
}

function jsxOpeningSite(element: Node, source: string, cursor: int32): SgJsxSite | null {
	const tag = element.typeExpr!;
	const tagStart = sgGetLineOffset(source, tag.location.line) + tag.location.column - 1;
	if (cursor < tagStart) return null;
	if (cursor <= tagStart + (tag.data as IdentifierData).name.byteLength) return { element, onTag: true, afterTagDot: false, editing: null };
	let i = tagStart + (element.data as JSXElementData).jsxTag.byteLength;
	if (cursor <= i) return { element, onTag: false, afterTagDot: true, editing: null };
	while (i < cursor) {
		const c = source.byteAt(i);
		if (c == ">".code || c == "/".code) return null;
		if (c == "\"".code || c == "'".code || c == "{".code) {
			const end = jsxValueEnd(source, i);
			if (cursor <= end) return null;
			i = end + 1;
			continue;
		}
		i += 1;
	}
	let editing: Node | null = null;
	for (const attr of (element.data as JSXElementData).jsxAttrs) {
		if (attr.kind != NodeKind.JSXAttribute) continue;
		const start = sgGetLineOffset(source, attr.location.line) + attr.location.column - 1;
		if (cursor >= start && cursor <= start + (attr.data as JSXAttributeData).jsxAttrName.byteLength) editing = attr;
	}
	return { element, onTag: false, afterTagDot: false, editing };
}

// The offset of the byte closing the attribute value opened at `open`: its quote, or the brace
// balancing it (strings inside braces skipped).
function jsxValueEnd(source: string, open: int32): int32 {
	const first = source.byteAt(open);
	let quote = first == "{".code ? 0 : first;
	let depth = 0;
	let i = open + 1;
	while (i < source.byteLength) {
		const c = source.byteAt(i);
		if (quote != 0) {
			if (c == "\\".code) i += 1;
			else if (c == quote) {
				if (first != "{".code) return i;
				quote = 0;
			}
		} else if (c == "\"".code || c == "'".code || c == "`".code) {
			quote = c;
		} else if (c == "{".code) {
			depth += 1;
		} else if (c == "}".code) {
			if (depth == 0) return i;
			depth -= 1;
		}
		i += 1;
	}
	return i;
}

// TS completes a tag from IntrinsicElements' properties and an attribute from the props type's
// properties, leaving out the attributes already written except the one being edited. Each
// candidate carries the declaring type's location, from which the handler reads the field doc.
export function sgCompleteJsx(ctx: CheckerContext, site: SgJsxSite, prefix: string): SgSuggest[] {
	const result: SgSuggest[] = [];
	const anchor = site.onTag ? site.element.typeExpr!.location : site.element.location;
	const contextual = sgQueryContextualTypeAt(ctx, anchor.line, anchor.column);
	if (contextual == null || contextual.symType == null) return result;
	const t = peelToStructOrUnion(contextual.symType);
	if (t == null || t.kind != TypeKind.Struct || t.typeNames == null) return result;
	const container = declaringSymOf(contextual.symType);
	const written = new HashSet<string>();
	const spread = new HashSet<string>();
	if (!site.onTag) {
		for (const attr of (site.element.data as JSXElementData).jsxAttrs) {
			if (attr.kind == NodeKind.JSXAttribute && attr != site.editing) written.add((attr.data as JSXAttributeData).jsxAttrName);
			if (attr.kind == NodeKind.JSXSpreadAttribute) {
				const at = (attr.data as JSXSpreadAttributeData).jsxSpreadArg.location;
				const named = sgQueryAtPosition(ctx, at.line, at.column);
				const given = named != null ? peelToStructOrUnion(named.symType) : null;
				if (given != null && given.kind == TypeKind.Struct && given.typeNames != null) for (const name of given.typeNames) spread.add(name);
			}
		}
	}
	const optional = t.optionalFields != null ? t.optionalFields : [];
	for (let fi = 0; fi < t.typeNames.length; fi += 1) {
		const name = t.typeNames[fi];
		if (written.has(name)) continue;
		const ps = sgPrefixMatch(prefix, name);
		if (ps <= 0) continue;
		const found = fieldDeclarer(container, name);
		const declarer = found != null ? found : container;
		result.push({
			sym: null, name, kind: SymbolKind.Property,
			symType: fi < t.typeChildren.length ? t.typeChildren[fi] : noneType(),
			location: declarer != null && declarer.location != null ? declarer.location : makeLoc(0, 0),
			modulePath: declarer != null ? declarer.modulePath : "",
			containerName: declarer != null ? declarer.name : "",
			prefixScore: ps, scopeDepth: 0, sortText: spread.has(name) ? "13" : optional.indexOf(name) >= 0 ? "12" : "", contextFit: true,
			isExported: false, isMutable: false, usageCount: 0,
		});
	}
	return result;
}

// ===== sgGetPrefix — extract word fragment at cursor =====

export function sgGetPrefix(source: string, line: int32, col: int32): string {
	const lineOffset = sgGetLineOffset(source, line);
	const cursorOffset = lineOffset + col;
	let start = cursorOffset;
	while (start > 0 && sgIsIdentByte(source.byteAt(start - 1))) {
		start = start - 1;
	}
	if (start >= cursorOffset) return "";
	return source.slice(start, cursorOffset);
}

// ===== sgGetCompletionCandidates — collect matching symbols =====

function sgCompleteMemberAccess(ctx: CheckerContext, prefix: string, nullableReceiver: Type | null, staticOwner: Symbol | null): SgSuggest[] {
	const result: SgSuggest[] = [];
	if (nullableReceiver == null) return result;
	const receiverType: Type = nonNullMemberOfNullable(nullableReceiver) ?? nullableReceiver;
	// Unwrap Ref/Ptr to get inner struct (class instances are Ref<Struct>)
	let rt: Type = receiverType;
	if (rt.kind == TypeKind.Ref || rt.kind == TypeKind.Ptr) {
		rt = unwrapRef(rt);
	}
	rt = positionalFieldsOf(receiverType) ?? rt;
	// Dot completion: properties from receiver type
	if (rt.kind == TypeKind.Struct) {
		for (let i = 0; i < rt.typeNames.length; i = i + 1) {
			const propName = rt.typeNames[i];
			const ps = sgPrefixMatch(prefix, propName);
			if (ps > 0) {
				const propType = i < rt.typeChildren.length
					? rt.typeChildren[i] : noneType();
				const loc = makeLoc(0, 0);
				const item: SgSuggest = {
					sym: null, name: propName, kind: SymbolKind.Property, symType: propType,
					location: loc, modulePath: "", containerName: "",
					prefixScore: ps, scopeDepth: 0, sortText: "", contextFit: false,
					isExported: false, isMutable: false, usageCount: 0,
				};
				result.push(item);
			}
		}
	}
	// Enum member completion
	if (rt.kind == TypeKind.Enum) {
		for (let i = 0; i < rt.typeNames.length; i = i + 1) {
			const memberName = rt.typeNames[i];
			const ps = sgPrefixMatch(prefix, memberName);
			if (ps > 0) {
				const loc = makeLoc(0, 0);
				const item: SgSuggest = {
					sym: null, name: memberName, kind: SymbolKind.Property, symType: rt,
					location: loc, modulePath: "", containerName: "",
					prefixScore: ps, scopeDepth: 0, sortText: "", contextFit: false,
					isExported: false, isMutable: false, usageCount: 0,
				};
				result.push(item);
			}
		}
	}
	// A namespace import completes to the module's exports
	if (rt.kind == TypeKind.Module) {
		const modExports = findModuleExports(ctx.exportRegistry, rt.typeName);
		if (modExports != null) {
			for (const exported of modExports.symbols) {
				const ps = sgPrefixMatch(prefix, exported.name);
				if (ps == 0 || exported.sym == null) continue;
				result.push({
					sym: exported.sym, name: exported.name, kind: exported.sym.symbolKind, symType: exported.sym.symbolType,
					location: exported.sym.location, modulePath: rt.typeName, containerName: "",
					prefixScore: ps, scopeDepth: 0, sortText: "", contextFit: false,
					isExported: true, isMutable: false, usageCount: 0,
				});
			}
		}
		sgSortSuggestions(result);
		return result;
	}
	// Extension methods — type-based matching (shared with checker)
	if (ctx.extensionRegistry != null) {
		// Collect unique method names first, then filter by receiver type
		const seenMethods: string[] = [];
		const exts = extensionsOf(ctx.extensionRegistry);
		for (let j = 0; j < exts.length; j = j + 1) {
			const ext = exts[j];
			const ps = sgPrefixMatch(prefix, ext.methodName);
			if (ps == 0) continue;
			// Deduplicate: skip if we already added this method name
			let seen = false;
			for (let si = 0; si < seenMethods.length; si = si + 1) {
				if (seenMethods[si] == ext.methodName) { seen = true; }
			}
			if (seen) continue;
			// Type-based receiver matching (same algo as checker)
			const allByName = findAllExtensionsByName(ctx.extensionRegistry, ext.methodName);
			const matched = staticOwner != null ? filterStaticExtsByOwner(allByName, staticOwner) : filterExtsByReceiverType(allByName, receiverType);
			if (matched.length > 0) {
				seenMethods.push(ext.methodName);
				// Use first match's type; strip receiver param for instance extensions
				const bestExt = matched[0];
				let sigType = getExtFnType(bestExt);
				if (!bestExt.isStatic && sigType.typeChildren != null && sigType.typeChildren.length > 0) {
					if (hasGenericParams(sigType.typeChildren[0])) {
						const bindings = createUnifyBindings();
						unifyType(sigType.typeChildren[0], receiverType, bindings);
						sigType = substituteBound(sigType, bindings);
					}
					sigType = stripReceiverParam(sigType);
				}
				const loc = makeLoc(0, 0);
				const item: SgSuggest = {
					sym: bestExt.sym, name: bestExt.methodName, kind: SymbolKind.Method, symType: sigType,
					location: loc, modulePath: "", containerName: "",
					prefixScore: ps, scopeDepth: 0, sortText: "", contextFit: false,
					isExported: false, isMutable: false, usageCount: 0,
				};
				result.push(item);
			}
		}
	}
	sgSortSuggestions(result);
	return result;
}

export function sgGetCompletionCandidates(ctx: CheckerContext, kind: SgCompletionKind, prefix: string, receiverType: Type | null, staticOwner: Symbol | null = null): SgSuggest[] {
	if (kind == SgCompletionKind.MemberAccess) {
		return sgCompleteMemberAccess(ctx, prefix, receiverType, staticOwner);
	}

	// Walk scope chain for Identifier or TypeAnnotation
	const result: SgSuggest[] = [];
	const extNames = sgBuildExtensionNameSet(ctx);
	const usages = sgUsageCounts(ctx);
	let scope = ctx.table.current;
	let depth = 0;
	while (scope != null) {
		for (const sym of scope.symbols.values()) {
			const ps = sgPrefixMatch(prefix, sym.name);
			if (ps > 0) {
				// Skip prelude extension methods at Global scope — they only appear via member access.
				// Explicitly imported extensions at Module scope are kept.
				if (scope.scopeKind == ScopeKind.Global && extNames.has(sym.name)) continue;
				const inTypeCtx = kind == SgCompletionKind.TypeAnnotation;
				const cf = inTypeCtx == sgIsTypeKind(sym.symbolKind);
				if (!inTypeCtx || sgIsTypeKind(sym.symbolKind)) {
					const item: SgSuggest = {
						sym: sym, name: sym.name, kind: sym.symbolKind, symType: sym.symbolType,
						location: sym.location, modulePath: sym.modulePath, containerName: "",
						prefixScore: ps, scopeDepth: depth, sortText: scope.scopeKind == ScopeKind.Global ? "15" : "11", contextFit: cf,
						isExported: hasFlag(sym, SymbolFlag.Exported), isMutable: hasFlag(sym, SymbolFlag.Mutable),
						usageCount: usages.get(sym) ?? 0,
					};
					result.push(item);
				}
			}
		}
		scope = scope.parent;
		depth = depth + 1;
	}

	sgSortSuggestions(result);
	return result;
}

// ===== Locals in scope at the cursor =====

// The names the cursor's enclosing functions and blocks declare, innermost first, so an inner
// name shadows an outer one; the checker's scope chain holds only module and global names once
// checking is done. Every local of an enclosing scope is listed, a later one included.
export function sgCompleteLocals(ctx: CheckerContext, program: Node, line: int32, col: int32, prefix: string, typesOnly: boolean): SgSuggest[] {
	const result: SgSuggest[] = [];
	const seen: HashSet<string> = new HashSet<string>();
	const usages = sgUsageCounts(ctx);
	const add = (at: SourceLocation | null): void => {
		if (at == null) return;
		const sg = sgQueryAtPosition(ctx, at.line, at.column);
		if (sg == null || sg.sym == null || seen.has(sg.name) || (typesOnly && !sgIsTypeKind(sg.kind))) return;
		const ps = sgPrefixMatch(prefix, sg.name);
		if (ps == 0) return;
		seen.add(sg.name);
		result.push({
			sym: sg.sym, name: sg.name, kind: sg.kind, symType: sg.symType,
			location: sg.sym.location, modulePath: sg.sym.modulePath, containerName: "",
			prefixScore: ps, scopeDepth: 0, sortText: "11", contextFit: true,
			isExported: false, isMutable: hasFlag(sg.sym, SymbolFlag.Mutable), usageCount: usages.get(sg.sym) ?? 0,
		});
	};
	const declared = (written: Node | null): void => {
		if (written == null) return;
		const stmt = written.kind == NodeKind.DecoratedDecl ? (written.data as DecoratedDeclData).decoratedNode : written;
		if (stmt.kind == NodeKind.VariableDecl) add((stmt.data as VariableDeclData).nameLocation);
		if (stmt.kind == NodeKind.FunctionDecl) add((stmt.data as FunctionDeclData).nameLocation);
		if (stmt.kind == NodeKind.ClassDecl) add((stmt.data as ClassDeclData).nameLocation);
	};
	const visit = (node: Node): void => {
		if (sgBefore(line, col, node.location.line, node.location.column)) return;
		const end = sgScopeEnd(node);
		if (end != null && end.endLine > 0 && !sgBefore(line, col, end.endLine, end.endColumn)) return;
		forEachChild(node, visit);
		if (end == null || end.endLine == 0) return;
		if (node.kind == NodeKind.BlockStmt) {
			for (const stmt of (node.data as BlockStmtData).statements) declared(stmt);
		} else if (node.kind == NodeKind.ForStmt) {
			declared((node.data as ForStmtData).forInit);
		} else if (node.kind == NodeKind.ForOfStmt) {
			add((node.data as ForOfStmtData).bindingLocation);
		} else if (node.kind == NodeKind.TryCatchStmt) {
			const d = node.data as TryCatchStmtData;
			if (d.hasCatchClause && d.catchBody != null && !sgBefore(line, col, d.catchBody.location.line, d.catchBody.location.column)) add(d.catchBindingLocation);
		} else if (sgFunctionBody(node) != null && node.paramLocations != null) {
			for (const at of node.paramLocations) add(at);
		}
	};
	forEachChild(program, visit);
	return result;
}

// (line, col) comes before (atLine, atCol).
function sgBefore(line: int32, col: int32, atLine: int32, atCol: int32): boolean {
	return line < atLine || (line == atLine && col < atCol);
}

function sgFunctionBody(node: Node): Node | null {
	return match (node.kind) {
		NodeKind.FunctionDecl => (node.data as FunctionDeclData).fnBody,
		NodeKind.MethodDecl => (node.data as MethodDeclData).methodBody,
		NodeKind.ConstructorDecl => (node.data as ConstructorDeclData).ctorBody,
		NodeKind.ArrowFunction => (node.data as ArrowFunctionData).arrowBody,
		NodeKind.FunctionExpr => (node.data as FunctionExprData).funcExprBody,
		_ => null,
	};
}

// Where a node's scope ends: its own stamped end, else its function body's.
function sgScopeEnd(node: Node): SourceLocation | null {
	if (node.location.endLine > 0) return node.location;
	const body = sgFunctionBody(node);
	return body != null && body.location.endLine > 0 ? body.location : null;
}

// ===== Document Symbols — collect top-level declarations =====

// Join field/member names as "a, b, c" — truncated to 3 items
function sgJoinFieldNames(names: string[]): string {
	if (names.length == 0) return "";
	let result = "";
	const limit = 3;
	const maxLen = names.length < limit ? names.length : limit;
	for (let i = 0; i < maxLen; i = i + 1) {
		if (i > 0) result = result + ", ";
		result = result + names[i];
	}
	if (names.length > limit) result = result + ", ...";
	return result;
}

function sgDeclaredSymAt(ctx: CheckerContext, loc: SourceLocation): Symbol | null {
	if (ctx.symRecords == null || loc == null) return null;
	for (const rec of ctx.symRecords) {
		if (rec.isDecl && rec.line == loc.line && rec.col == loc.column) return rec.sym;
	}
	return null;
}

function sgGetSymbolDetail(ctx: CheckerContext, loc: SourceLocation): string {
	const sym = sgDeclaredSymAt(ctx, loc);
	if (sym == null) return "";
	if (sym.symbolType == null) return "";
	return sgTypeToString(sym.symbolType);
}

function sgCollectClassChildren(members: Node[]): SgDocumentSymbol[] {
	const children: SgDocumentSymbol[] = [];
	for (let i = 0; i < members.length; i = i + 1) {
		const member = members[i];
		if (member == null) continue;
		if (member.kind == NodeKind.MethodDecl) {
			const md = member.data as MethodDeclData;
			const params = sgJoinFieldNames(md.methodParamTypes);
			const dt = "(" + params + ")" + (md.methodReturnType != "" ? " => " + md.methodReturnType : "");
			children.push({ name: md.methodName, kind: SymbolKind.Method, location: member.location, detail: dt, isMutable: false, children: [] });
		}
		if (member.kind == NodeKind.PropertyDecl) {
			const pd = member.data as PropertyDeclData;
			children.push({ name: pd.propName, kind: SymbolKind.Property, location: member.location, detail: pd.propType, isMutable: false, children: [] });
		}
		if (member.kind == NodeKind.ConstructorDecl) {
			const ct = member.data as ConstructorDeclData;
			const params = sgJoinFieldNames(ct.ctorParamTypes);
			children.push({ name: "constructor", kind: SymbolKind.Method, location: member.location, detail: "(" + params + ")", isMutable: false, children: [] });
		}
	}
	return children;
}

function sgCollectInterfaceChildren(ifd: InterfaceDeclData, loc: SourceLocation): SgDocumentSymbol[] {
	const children: SgDocumentSymbol[] = [];
	for (let i = 0; i < ifd.interfaceFields.length; i = i + 1) {
		const fieldType = i < ifd.interfaceFieldTypes.length ? ifd.interfaceFieldTypes[i] : "";
		children.push({ name: ifd.interfaceFields[i], kind: SymbolKind.Property, location: loc, detail: fieldType, isMutable: false, children: [] });
	}
	return children;
}

function sgCollectEnumChildren(ed: EnumDeclData, loc: SourceLocation): SgDocumentSymbol[] {
	const children: SgDocumentSymbol[] = [];
	for (let i = 0; i < ed.enumMembers.length; i = i + 1) {
		const val = i < ed.enumValues.length ? "" + ed.enumValues[i] : "";
		children.push({ name: ed.enumMembers[i], kind: SymbolKind.Property, location: loc, detail: val, isMutable: false, children: [] });
	}
	return children;
}

function sgExternSymbolKind(ek: ExternKind): SymbolKind {
	return match (ek) {
		ExternKind.Class => SymbolKind.Class,
		ExternKind.Interface => SymbolKind.Interface,
		ExternKind.Struct => SymbolKind.Struct,
		ExternKind.Type => SymbolKind.TypeAlias,
		ExternKind.Enum => SymbolKind.Enum,
		ExternKind.Macro => SymbolKind.Macro,
		ExternKind.Const | ExternKind.Var | ExternKind.Let => SymbolKind.Variable,
		_ => SymbolKind.Function,
	};
}

function sgCollectPatternNames(pattern: Node, isMutable: boolean, ctx: CheckerContext, result: SgDocumentSymbol[]): void {
	if (pattern == null) return;
	if (pattern.kind == NodeKind.Identifier) {
		const id = pattern.data as IdentifierData;
		if (id.name == "_") return;
		const dt = sgGetSymbolDetail(ctx, pattern.location);
		result.push({ name: id.name, kind: SymbolKind.Variable, location: pattern.location, detail: dt, isMutable, children: [] });
		return;
	}
	if (pattern.kind == NodeKind.ArrayPattern) {
		const ap = pattern.data as ArrayPatternData;
		for (const el of ap.patternElements) sgCollectPatternNames(el, isMutable, ctx, result);
		return;
	}
	if (pattern.kind == NodeKind.ObjectPattern) {
		const op = pattern.data as ObjectPatternData;
		for (const prop of op.patternProps) sgCollectPatternNames(prop, isMutable, ctx, result);
		return;
	}
	if (pattern.kind == NodeKind.ObjectPatternProp) {
		const pp = pattern.data as ObjectPatternPropData;
		sgCollectPatternNames(pp.propAlias, isMutable, ctx, result);
		return;
	}
	if (pattern.kind == NodeKind.SpreadExpr) {
		const sp = pattern.data as SpreadExprData;
		sgCollectPatternNames(sp.spreadArg, isMutable, ctx, result);
		return;
	}
}

function sgCollectOneSymbol(node: Node, ctx: CheckerContext, result: SgDocumentSymbol[]): void {
	if (node == null) return;

	if (node.kind == NodeKind.FunctionDecl) {
		const fd = node.data as FunctionDeclData;
		const dt = sgGetSymbolDetail(ctx, fd.nameLocation);
		const item: SgDocumentSymbol = { name: fd.fnName, kind: SymbolKind.Function, location: node.location, detail: dt, isMutable: false, children: [] };
		result.push(item);
		return;
	}
	if (node.kind == NodeKind.VariableDecl) {
		const vd = node.data as VariableDeclData;
		const dt = sgGetSymbolDetail(ctx, vd.nameLocation);
		const mut = vd.declKind != DeclKind.Const;
		const item: SgDocumentSymbol = { name: vd.declName, kind: SymbolKind.Variable, location: node.location, detail: dt, isMutable: mut, children: [] };
		result.push(item);
		return;
	}
	if (node.kind == NodeKind.InterfaceDecl || node.kind == NodeKind.StructDecl) {
		const ifd = node.data as InterfaceDeclData;
		const dt = sgJoinFieldNames(ifd.interfaceFields);
		const children = sgCollectInterfaceChildren(ifd, node.location);
		const skind = node.kind == NodeKind.StructDecl ? SymbolKind.Struct : SymbolKind.Interface;
		const item: SgDocumentSymbol = { name: ifd.interfaceName, kind: skind, location: node.location, detail: dt, isMutable: false, children };
		result.push(item);
		return;
	}
	if (node.kind == NodeKind.EnumDecl) {
		const ed = node.data as EnumDeclData;
		const dt = sgJoinFieldNames(ed.enumMembers);
		const children = sgCollectEnumChildren(ed, node.location);
		const item: SgDocumentSymbol = { name: ed.enumName, kind: SymbolKind.Enum, location: node.location, detail: dt, isMutable: false, children };
		result.push(item);
		return;
	}
	if (node.kind == NodeKind.ClassDecl) {
		const cd = node.data as ClassDeclData;
		const children = sgCollectClassChildren(cd.classBody);
		const item: SgDocumentSymbol = { name: cd.className, kind: SymbolKind.Class, location: node.location, detail: cd.classExtends, isMutable: false, children };
		result.push(item);
		return;
	}
	if (node.kind == NodeKind.ActorDecl) {
		const ad = node.data as ActorDeclData;
		const children = sgCollectClassChildren(ad.actorBody);
		const item: SgDocumentSymbol = { name: ad.actorName, kind: SymbolKind.Actor, location: node.location, detail: "", isMutable: false, children };
		result.push(item);
		return;
	}
	if (node.kind == NodeKind.TypeAliasDecl) {
		const td = node.data as TypeAliasDeclData;
		const dt = sgGetSymbolDetail(ctx, td.nameLocation);
		const item: SgDocumentSymbol = { name: td.aliasName, kind: SymbolKind.TypeAlias, location: node.location, detail: dt, isMutable: false, children: [] };
		result.push(item);
		return;
	}
	if (node.kind == NodeKind.ExportDecl) {
		const xd = node.data as ExportDeclData;
		sgCollectOneSymbol(xd.exportedDecl, ctx, result);
		return;
	}
	if (node.kind == NodeKind.DecoratedDecl) {
		const dcd = node.data as DecoratedDeclData;
		sgCollectOneSymbol(dcd.decoratedNode, ctx, result);
		return;
	}
	if (node.kind == NodeKind.MacroDecl) {
		const mcd = node.data as MacroDeclData;
		const sig = "(" + sgJoinFieldNames(mcd.macroDeclParamTypes) + ")" + (mcd.macroDeclReturnType != "" ? " => " + mcd.macroDeclReturnType : "");
		const kw = node.flags.has(NodeFlag.Converter) ? "converter " : "macro ";
		const item: SgDocumentSymbol = { name: mcd.macroDeclName, kind: SymbolKind.Macro, location: node.location, detail: kw + sig, isMutable: false, children: [] };
		result.push(item);
		return;
	}
	if (node.kind == NodeKind.TestDecl) {
		const tsd = node.data as TestDeclData;
		const item: SgDocumentSymbol = { name: tsd.testName, kind: SymbolKind.Function, location: node.location, detail: "test", isMutable: false, children: [] };
		result.push(item);
		return;
	}
	if (node.kind == NodeKind.ExternDecl) {
		const xtd = node.data as ExternDeclData;
		const mut = xtd.externKind == ExternKind.Var || xtd.externKind == ExternKind.Let;
		const item: SgDocumentSymbol = { name: xtd.externName, kind: sgExternSymbolKind(xtd.externKind), location: node.location, detail: xtd.externType, isMutable: mut, children: [] };
		result.push(item);
		return;
	}
	if (node.kind == NodeKind.DestructuringDecl) {
		const dsd = node.data as DestructuringDeclData;
		sgCollectPatternNames(dsd.destrPattern, !dsd.destrIsConst, ctx, result);
		return;
	}
}

export function sgCollectSymbolsInFile(ctx: CheckerContext, program: Node): SgDocumentSymbol[] {
	const result: SgDocumentSymbol[] = [];
	if (program == null || program.kind != NodeKind.Program) return result;
	const pd = program.data as ProgramData;
	for (let i = 0; i < pd.programStmts.length; i = i + 1) {
		sgCollectOneSymbol(pd.programStmts[i], ctx, result);
	}
	return result;
}

// ===== Signature Help — format function signatures =====

function sgBuildSignatureInfo(name: string, fnType: Type): SgSignatureInfo {
	const paramLabels: string[] = [];
	let label = name + "(";
	for (let i = 0; i < fnType.typeChildren.length; i = i + 1) {
		if (i > 0) label = label + ", ";
		const paramLabel = sgParamMode(fnType.typeChildren[i]) + sgParamText(fnType, i, 0);
		paramLabels.push(paramLabel);
		label = label + paramLabel;
	}
	label = label + "): " + sgTypeToString(fnType.typeReturn);
	const info: SgSignatureInfo = { label, paramLabels };
	return info;
}

export function sgFormatSignature(sym: Symbol | null): SgSignatureInfo[] {
	const result: SgSignatureInfo[] = [];
	if (sym == null) return result;
	if (sym.symbolType == null || sym.symbolType.kind != TypeKind.Function) return result;

	// Main signature
	const main = sgBuildSignatureInfo(sym.name, sym.symbolType);
	result.push(main);

	// Overloads
	for (let i = 0; i < sym.overloads.length; i = i + 1) {
		const ovl = sym.overloads[i];
		if (ovl.symbolType != null && ovl.symbolType.kind == TypeKind.Function) {
			const ovlInfo = sgBuildSignatureInfo(sym.name, ovl.symbolType);
			result.push(ovlInfo);
		}
	}

	return result;
}

// ===== sgFormatExtensionSignatures — build signatures filtered by receiver type =====

export function sgFormatExtensionSignatures(ctx: CheckerContext, methodName: string, receiverType: Type, receiverSym: Symbol | null = null): SgSignatureInfo[] {
	if (ctx.extensionRegistry == null || receiverType == null) return [];
	const allByName = findAllExtensionsByName(ctx.extensionRegistry, methodName);
	const matched = filterExtsByReceiverType(allByName, receiverType);
	if (receiverSym != null) {
		for (const owned of filterStaticExtsByOwner(allByName, receiverSym)) matched.push(owned);
	}
	const result: SgSignatureInfo[] = [];
	for (let i = 0; i < matched.length; i = i + 1) {
		const ext = matched[i];
		let fnType = getExtFnType(ext);
		if (fnType == null || fnType.kind != TypeKind.Function) continue;
		if (!ext.isStatic && fnType.typeChildren.length > 0) {
			fnType = stripReceiverParam(fnType);
		}
		result.push(sgBuildSignatureInfo(methodName, fnType));
	}
	return result;
}

// ===== sgGetCalleeAtCursor — find function name for signature help =====

// Scans backwards from cursor to matching unclosed '(', then extracts
// the identifier before it (the callee name).
// Returns "" if no enclosing call found.
// Text-based fallback — used when parser can't produce CallExpr (incomplete source).
function sgGetCalleeAtCursor(source: string, line: int32, col: int32): string {
	const lineOffset = sgGetLineOffset(source, line);
	const cursorOffset = lineOffset + col;
	let pos = cursorOffset - 1;
	let depth = 0;

	// Find the matching unclosed '('
	while (pos >= 0) {
		const ch = source.byteAt(pos);
		if (ch == ")".code) { depth = depth + 1; }
		if (ch == "(".code) {
			if (depth == 0) {
				// Found the open paren. Now extract the identifier before it.
				let end = pos;
				pos = pos - 1;
				while (pos >= 0) {
					const ws = source.byteAt(pos);
					if (ws != " ".code && ws != "\t".code) {
						let identEnd = pos + 1;
						// Scan backwards through identifier chars
						while (pos >= 0) {
							const ic = source.byteAt(pos);
							if (sgIsIdentByte(ic)) {
								pos = pos - 1;
							} else {
								return source.slice(pos + 1, identEnd);
							}
						}
						return source.slice(0, identEnd);
					}
					pos = pos - 1;
				}
				return "";
			}
			depth = depth - 1;
		}
		pos = pos - 1;
	}
	return "";
}

// ===== sgGetReceiverAtCursor — extract receiver for dot calls =====
// For "console.log(x", returns "console". For "foo(x", returns "".
// Scans backwards from the callee identifier to find "." + identifier pattern.

function sgGetReceiverAtCursor(source: string, line: int32, col: int32): string {
	const lineOffset = sgGetLineOffset(source, line);
	const cursorOffset = lineOffset + col;
	let pos = cursorOffset - 1;
	let depth = 0;
	// Find matching unclosed '('
	while (pos >= 0) {
		const ch = source.byteAt(pos);
		if (ch == ")".code) { depth = depth + 1; }
		if (ch == "(".code) {
			if (depth == 0) {
				// Skip backwards past callee identifier
				pos = pos - 1;
				while (pos >= 0 && (source.byteAt(pos) == " ".code || source.byteAt(pos) == "\t".code)) {
					pos = pos - 1;
				}
				while (pos >= 0 && sgIsIdentByte(source.byteAt(pos))) {
					pos = pos - 1;
				}
				if (pos >= 0 && source.byteAt(pos) == ".".code) {
					pos = pos - 1;
					// Extract receiver identifier
					const recEnd = pos + 1;
					while (pos >= 0 && sgIsIdentByte(source.byteAt(pos))) {
						pos = pos - 1;
					}
					return source.slice(pos + 1, recEnd);
				}
				return "";
			}
			depth = depth - 1;
		}
		pos = pos - 1;
	}
	return "";
}

// ===== Active Parameter — count commas from nearest unclosed ( =====

function sgCountActiveParam(source: string, line: int32, col: int32): number {
	const lineOffset = sgGetLineOffset(source, line);
	const cursorOffset = lineOffset + col;
	let pos = cursorOffset - 1;
	let depth = 0;
	let commas = 0;
	while (pos >= 0) {
		const ch = source.byteAt(pos);
		if (ch == ")".code) { depth = depth + 1; }
		if (ch == "(".code) {
			if (depth == 0) return commas;
			depth = depth - 1;
		}
		if (ch == ",".code && depth == 0) { commas = commas + 1; }
		pos = pos - 1;
	}
	return commas;
}

// ===== Inlay Hints — type annotations + parameter names =====

export enum SgInlayHintKind {
	Type,       // 1 in LSP
	Parameter,  // 2 in LSP
	Exception,  // mapped to 1 (Type) in LSP — shows "throws ErrorType"
}

export interface SgInlayHint {
	label: string;
	line: int32;
	col: int32;
	hintKind: SgInlayHintKind;
}

// Walk top-level statements in range [startLine, endLine] (1-indexed, inclusive).
// Collect type hints for variables without annotations,
// and parameter name hints at call sites.
export function sgCollectInlayHints(
	ctx: CheckerContext, program: Node, startLine: int32, endLine: int32
): SgInlayHint[] {
	const result: SgInlayHint[] = [];
	const pd = program.data as ProgramData;
	for (let i = 0; i < pd.programStmts.length; i = i + 1) {
		const stmt = pd.programStmts[i];
		sgCollectHintsInNode(ctx, stmt, startLine, endLine, result);
	}
	return result;
}

function sgCollectHintsInNode(
	ctx: CheckerContext, node: Node, startLine: int32, endLine: int32, hints: SgInlayHint[]
): void {
	if (node == null) return;
	if (node.location.line > endLine) return;
	if (!node.flags.has(NodeFlag.FromTemplate)) sgCollectOwnHints(ctx, node, startLine, endLine, hints);
	forEachChild(node, (child: Node): void => {
		sgCollectHintsInNode(ctx, child, startLine, endLine, hints);
	});
}

function sgCollectOwnHints(
	ctx: CheckerContext, node: Node, startLine: int32, endLine: int32, hints: SgInlayHint[]
): void {
	if (node.kind == NodeKind.VariableDecl) {
		sgCollectVarTypeHint(ctx, node, startLine, endLine, hints);
		sgCollectArraySizeHint(node, startLine, endLine, hints);
	} else if (node.kind == NodeKind.FunctionDecl) {
		sgCollectReturnTypeHint(ctx, node, startLine, endLine, hints);
		sgCollectExceptionHints(ctx, node, startLine, endLine, hints);
	} else if (node.kind == NodeKind.TryExpr) {
		sgCollectExceptionHints(ctx, node, startLine, endLine, hints);
	} else if (node.kind == NodeKind.CallExpr && !node.flags.has(NodeFlag.ProtocolCall)) {
		sgCollectCallParamHints(ctx, node, startLine, endLine, hints);
	}
}

function sgCollectVarTypeHint(
	ctx: CheckerContext, node: Node, startLine: int32, endLine: int32, hints: SgInlayHint[]
): void {
	const vd = node.data as VariableDeclData;
	if (node.location.line < startLine) return;
	if (node.location.line > endLine) return;

	// Only show hint if no explicit type annotation
	if (vd.declType.length > 0) return;

	const sym = node.resolvedSym;
	if (sym == null) return;
	if (sym.symbolKind != SymbolKind.Variable && sym.symbolKind != SymbolKind.Parameter) return;
	if (sym.symbolType == null) return;
	if (isUnresolvedType(sym.symbolType)) return;
	if (sym.symbolType.kind == TypeKind.Error) return;

	let typeStr = sgTypeToString(sym.symbolType);
	// For `const a = new Array<T>(n)` — show `T[n]` instead of `T[]`
	if (typeStr.endsWith("[]") && vd.initializer != null && vd.initializer.kind == NodeKind.NewExpr) {
		const arraySizeStr = sgExtractNewArraySize(vd.initializer);
		if (arraySizeStr != "") {
			typeStr = `${typeStr.slice(0, typeStr.length - 1)}${arraySizeStr}]`;
		}
	}
	// Skip hint when variable name matches type name (e.g. const token: Token)
	if (sgCaseEqualStr(vd.declName, typeStr)) return;
	// Use nameLocation (the variable name's exact position) — node.location
	// points at the `let`/`const`/`var` keyword, so adding declName.length
	// would land the hint inside the keyword instead of after the name.
	const hint: SgInlayHint = {
		label: ": " + typeStr,
		line: vd.nameLocation.line,
		col: vd.nameLocation.column + vd.declName.length,
		hintKind: SgInlayHintKind.Type,
	};
	hints.push(hint);
}

// Extract the size argument from `new Array<T>(n)` as a display string.
// Returns "" if the initializer is not a sized Array constructor.
function sgExtractNewArraySize(init: Node): string {
	if (init.kind != NodeKind.NewExpr) return "";
	const nd = init.data as NewExprData;
	if (nd.newArguments.length != 1) return "";
	if (nd.newCallee == null || nd.newCallee.kind != NodeKind.Identifier) return "";
	if ((nd.newCallee.data as IdentifierData).name != "Array") return "";
	const sizeArg = nd.newArguments[0];
	if (sizeArg.kind == NodeKind.NumberLiteral) {
		const v = (sizeArg.data as NumberLiteralData).value;
		return String(v as int64);
	}
	if (sizeArg.kind == NodeKind.Identifier) return (sizeArg.data as IdentifierData).name;
	return "";
}

// For `const e: string[] = new Array(8)` → show trailing hint `string[8]` at end of line.
// LSP inlay hints can only insert text, not replace — so we show the full sized type as trailing.
function sgCollectArraySizeHint(
	node: Node, startLine: int32, endLine: int32, hints: SgInlayHint[]
): void {
	if (node.location.line < startLine || node.location.line > endLine) return;
	const vd = node.data as VariableDeclData;
	// Only for annotated arrays — unannotated case handled in sgCollectVarTypeHint
	if (vd.declType.length == 0) return;
	if (!vd.declType.endsWith("[]") && !vd.declType.endsWith("[ ]")) return;
	if (vd.initializer == null) return;
	const sizeStr = sgExtractNewArraySize(vd.initializer);
	if (sizeStr == "") return;
	// Show full sized type as trailing hint: "string[8]"
	// Extract element type from annotation (strip trailing "[]" or "[ ]")
	let elemType = vd.declType;
	if (elemType.endsWith("[ ]")) {
		elemType = elemType.slice(0, elemType.length - 3).trim();
	} else if (elemType.endsWith("[]")) {
		elemType = elemType.slice(0, elemType.length - 2).trim();
	}
	// Place at end of line — LSP renders trailing hints after all source text
	const endOfLineCol = 10000;
	const hint: SgInlayHint = {
		label: `${elemType}[${sizeStr}]`,
		line: node.location.line,
		col: endOfLineCol,
		hintKind: SgInlayHintKind.Type,
	};
	hints.push(hint);
}

function sgCollectReturnTypeHint(
	ctx: CheckerContext, node: Node, startLine: int32, endLine: int32, hints: SgInlayHint[]
): void {
	if (node.location.line < startLine) return;
	if (node.location.line > endLine) return;

	const fd = node.data as FunctionDeclData;
	// Only show hint if no explicit return type annotation
	if (fd.fnReturnType.length > 0) return;

	const sym = node.resolvedSym;
	if (sym == null) return;
	if (sym.symbolType == null) return;
	const retType = sym.symbolType.typeReturn;
	if (retType == null) return;
	if (isUnresolvedType(retType)) return;
	if (retType.kind == TypeKind.Error) return;
	if (retType.kind == TypeKind.Void) return;

	const typeStr = sgTypeToString(retType);
	// Position: after closing paren, before body. Use fnBody location - 2 as approximation.
	// Fallback uses nameLocation (the function name's exact position) because
	// node.location points at the `function` keyword.
	let hintCol = fd.nameLocation.column + fd.fnName.length;
	if (fd.fnBody != null) {
		hintCol = fd.fnBody.location.column - 1;
	}
	const hint: SgInlayHint = {
		label: ": " + typeStr,
		line: fd.nameLocation.line,
		col: hintCol,
		hintKind: SgInlayHintKind.Type,
	};
	hints.push(hint);
}

function sgCollectCallParamHints(
	ctx: CheckerContext, node: Node, startLine: int32, endLine: int32, hints: SgInlayHint[]
): void {
	const cd = node.data as CallExprData;
	if (node.location.line < startLine) return;
	if (node.location.line > endLine) return;

	const sym = sgCalleeSym(node);
	if (sym == null) return;
	if (sym.symbolType == null) return;
	if (sym.symbolType.kind != TypeKind.Function) return;

	// Get parameter names from the function type
	const paramNames = sym.symbolType.typeNames;
	if (paramNames.length == 0) return;

	const paramLimit = cd.arguments.length < paramNames.length ? cd.arguments.length : paramNames.length;
	for (let j = 0; j < paramLimit; j = j + 1) {
		const arg = cd.arguments[j];
		if (arg == null) { continue; }
		// Skip hints for trivially obvious args (same name as param)
		// Unwrap implicit conversion nodes (HiddenStdConv/HiddenSubConv) — they are
		// transparent to the user and shouldn't affect name-based hint suppression
		let argInner = arg;
		if (argInner.kind == NodeKind.HiddenStdConv || argInner.kind == NodeKind.HiddenSubConv) {
			const convData = argInner.data as HiddenStdConvData;
			if (convData.convExpr != null) argInner = convData.convExpr;
		}
		let argName = "";
		if (argInner.kind == NodeKind.Identifier) {
			const aid = argInner.data as IdentifierData;
			argName = aid.name;
		}
		if (argName != paramNames[j]) {
			// Walk to leftmost expression — several node kinds anchor location
			// at an internal operator (`(`, `.`, `[`, etc.), not at the
			// expression start. Use `argInner` (post-HiddenStdConv unwrap) so
			// implicit conversion wrappers don't shadow the real expression.
			const startLoc = sgLeftmostLocation(argInner);
			const hint: SgInlayHint = {
				label: paramNames[j] + ":",
				line: startLoc.line,
				col: startLoc.column,
				hintKind: SgInlayHintKind.Parameter,
			};
			hints.push(hint);
		}
	}
}

// Several expression node kinds anchor their location at an internal operator
// token rather than the leftmost source position:
//   CallExpr        → `(`              walk to callee
//   MemberExpr      → `.` / `?.`       walk to object
//   ArrayAccess     → `[`              walk to array
//   BinaryExpr      → operator         walk to left
//   ConditionalExpr → `?`              walk to condition
//   TypeAssertion   → `as`             walk to expr
//   UpdateExpr      → `++` / `--`      walk to arg ONLY when postfix (`x++`);
//                                       prefix (`++x`) has operator at leftmost.
// For positioning inlay hints at the start of an expression we walk down the
// leftmost child until we hit a node whose location is its true source start.
function sgLeftmostLocation(node: Node): SourceLocation {
	if (node.kind == NodeKind.CallExpr) {
		const cd = node.data as CallExprData;
		if (node.flags.has(NodeFlag.ProtocolCall) && cd.callee != null && cd.callee.kind == NodeKind.Identifier && cd.arguments.length > 0) {
			return sgLeftmostLocation(cd.arguments[0]);
		}
		if (cd.callee != null) return sgLeftmostLocation(cd.callee);
	}
	if (node.kind == NodeKind.MemberExpr) {
		const md = node.data as MemberExprData;
		if (md.object != null) return sgLeftmostLocation(md.object);
	}
	if (node.kind == NodeKind.ArrayAccess) {
		const ad = node.data as ArrayAccessData;
		if (ad.array != null) return sgLeftmostLocation(ad.array);
	}
	if (node.kind == NodeKind.BinaryExpr) {
		const bd = node.data as BinaryExprData;
		if (bd.left != null) return sgLeftmostLocation(bd.left);
	}
	if (node.kind == NodeKind.ConditionalExpr) {
		const td = node.data as ConditionalExprData;
		if (td.ternaryCondition != null) return sgLeftmostLocation(td.ternaryCondition);
	}
	if (node.kind == NodeKind.TypeAssertion) {
		const asd = node.data as TypeAssertionData;
		if (asd.asExpr != null) return sgLeftmostLocation(asd.asExpr);
	}
	if (node.kind == NodeKind.UpdateExpr) {
		const ud = node.data as UpdateExprData;
		if (!ud.isPrefix && ud.updateArg != null) return sgLeftmostLocation(ud.updateArg);
	}
	if (node.kind == NodeKind.HiddenDeref || node.kind == NodeKind.HiddenAddr) {
		const hd = node.data as HiddenDerefData;
		if (hd.expr != null) return sgLeftmostLocation(hd.expr);
	}
	if (node.kind == NodeKind.HiddenStdConv || node.kind == NodeKind.HiddenSubConv) {
		const hc = node.data as HiddenStdConvData;
		if (hc.convExpr != null) return sgLeftmostLocation(hc.convExpr);
	}
	return node.location;
}

// ===== Exception Inlay Hints =====

// Infer the return type of a call expression's callee.
function sgCalleeSym(call: Node): Symbol | null {
	const cd = call.data as CallExprData;
	if (cd.callee == null || cd.callee.kind != NodeKind.Identifier) return null;
	const sym = cd.callee.resolvedSym;
	if (sym == null) return null;
	const idx = cd.resolvedOverloadIdx;
	if (sym.overloads != null && idx > 0 && idx - 1 < sym.overloads.length) return sym.overloads[idx - 1];
	return sym;
}

function inferCalleeReturnType(ctx: CheckerContext, node: Node): Type | null {
	if (node.kind == NodeKind.CallExpr) {
		const sym = sgCalleeSym(node);
		if (sym != null && sym.symbolType != null && sym.symbolType.kind == TypeKind.Function) {
			return sym.symbolType.typeReturn;
		}
	}
	if (node.kind == NodeKind.Identifier) {
		const sym = node.resolvedSym;
		if (sym != null && sym.symbolType != null && sym.symbolType.kind == TypeKind.Function) {
			return sym.symbolType.typeReturn;
		}
	}
	return null;
}

// Collect exception hints for try expressions and functions returning Result<T,E>.
function sgCollectExceptionHints(
	ctx: CheckerContext, node: Node, startLine: int32, endLine: int32, hints: SgInlayHint[]
): void {
	// TryExpr: show the error type being caught
	if (node.kind == NodeKind.TryExpr) {
		if (node.location.line < startLine || node.location.line > endLine) return;
		const d = node.data as TryExprData;
		const argType = inferCalleeReturnType(ctx, d.tryArg);
		if (argType != null && isResult(argType) && getResultErrType(argType) != null) {
			const errTypeName = typeNameOf(getResultErrType(argType));
			if (errTypeName != "" && errTypeName != "unknown") {
				const hint: SgInlayHint = {
					label: "throws " + errTypeName,
					line: node.location.line,
					col: node.location.column + 3,
					hintKind: SgInlayHintKind.Exception,
				};
				hints.push(hint);
			}
		}
		return;
	}

	// FunctionDecl returning Result<T,E>: show "throws E" after function name.
	// Skip when the return type is explicitly annotated — the user already
	// sees `Result<T, E>` in source, so the hint would just repeat info.
	if (node.kind == NodeKind.FunctionDecl) {
		if (node.location.line < startLine || node.location.line > endLine) return;
		const fd = node.data as FunctionDeclData;
		if (fd.fnReturnType.length > 0) return;
		const retType = node.nodeType;
		if (retType != null && retType.kind == TypeKind.Function && retType.typeReturn != null) {
			if (isResult(retType.typeReturn) && getResultErrType(retType.typeReturn) != null) {
				const errName = typeNameOf(getResultErrType(retType.typeReturn));
				if (errName != "" && errName != "unknown") {
					// Use nameLocation — node.location points at the `function`
					// keyword, so adding fnName.length would land the hint
					// inside `function` instead of after the function name.
					const hint: SgInlayHint = {
						label: "throws " + errName,
						line: fd.nameLocation.line,
						col: fd.nameLocation.column + fd.fnName.length,
						hintKind: SgInlayHintKind.Exception,
					};
					hints.push(hint);
				}
			}
		}
	}
}

// ===== Semantic Tokens — server-side highlighting =====

// LSP Semantic Token Types (index = type ID, must match legend in handleInitialize):
// 0=namespace, 1=type, 2=class, 3=enum, 4=interface, 5=struct,
// 6=typeParameter, 7=parameter, 8=variable, 9=property,
// 10=enumMember, 11=event, 12=function, 13=method, 14=macro,
// 15=keyword, 16=modifier, 17=comment, 18=string, 19=number,
// 20=regexp, 21=operator, 22=decorator
//
// Modifiers (bit positions): 0=declaration, 1=definition, 2=readonly, 3=static

export interface SgSemanticToken {
	line: int32;       // 1-indexed (converted to 0-indexed by handler)
	col: int32;        // 1-indexed (converted to 0-indexed by handler)
	length: int32;
	tokenType: int32;  // index into legend
	modifiers: int32;  // bitmask
}

export function sgCollectSemanticTokens(ctx: CheckerContext, program: Node): SgSemanticToken[] {
	const result: SgSemanticToken[] = [];
	const recorded = new HashSet<string>();
	if (ctx.symRecords != null) {
		for (const rec of sortedRecords(ctx)) {
			const sym = rec.sym;
			if (sym == null || rec.colEnd <= rec.col || isKeywordRecord(rec)) continue;
			const at = `${rec.line}:${rec.col}`;
			if (recorded.has(at)) continue;
			recorded.add(at);
			result.push({ line: rec.line, col: rec.col, length: rec.colEnd - rec.col, tokenType: sgSymbolToTokenType(rec.kind), modifiers: recordModifiers(rec, sym) });
		}
	}
	if (program == null) return result;
	const walked: SgSemanticToken[] = [];
	sgCollectTokensInNode(ctx, program, walked);
	for (const tok of walked) {
		if (!recorded.has(`${tok.line}:${tok.col}`)) result.push(tok);
	}
	return result;
}

function isKeywordRecord(rec: SgSymRecord): boolean {
	return rec.name == "this" || (rec.isDecl && rec.kind == SymbolKind.Method && rec.name == "constructor");
}

function recordModifiers(rec: SgSymRecord, sym: Symbol): int32 {
	let mods: int32 = rec.isDecl ? 1 : 0;
	if (rec.kind == SymbolKind.Variable && !hasFlag(sym, SymbolFlag.Mutable)) mods = mods | 4;
	if (sym.builtinKind != BuiltinKind.None) mods = mods | 16;
	return mods;
}

// Map SymbolKind to semantic token type index
function sgSymbolToTokenType(kind: SymbolKind): int32 {
	if (kind == SymbolKind.Function) return 12;
	if (kind == SymbolKind.Method) return 13;
	if (kind == SymbolKind.Variable) return 8;
	if (kind == SymbolKind.Parameter) return 7;
	if (kind == SymbolKind.Class) return 2;
	if (kind == SymbolKind.Interface) return 4;
	if (kind == SymbolKind.Enum) return 3;
	if (kind == SymbolKind.TypeAlias) return 1;
	if (kind == SymbolKind.Property) return 9;
	return 8; // default: variable
}

function sgCollectTokensInNode(ctx: CheckerContext, node: Node, tokens: SgSemanticToken[]): void {
	if (node == null) return;
	const loc = node.location;

	if (node.kind == NodeKind.Identifier) return;

	// Declaration names get declaration modifier (bit 0)
	if (node.kind == NodeKind.FunctionDecl) {
		const fd = node.data as FunctionDeclData;
		if (fd.fnName.length > 0 && fd.nameLocation != null) {
			const tok: SgSemanticToken = { line: fd.nameLocation.line, col: fd.nameLocation.column, length: fd.fnName.length, tokenType: 12, modifiers: 1 };
			tokens.push(tok);
		}
		if (fd.fnBody != null) sgCollectTokensInNode(ctx, fd.fnBody, tokens);
		return;
	}

	if (node.kind == NodeKind.VariableDecl) {
		const vd = node.data as VariableDeclData;
		if (vd.declName.length > 0 && vd.nameLocation != null) {
			let mods = 1; // declaration
			if (vd.declKind == DeclKind.Const) {
				mods = 5; // declaration + readonly (1 + 4)
			}
			const tok: SgSemanticToken = { line: vd.nameLocation.line, col: vd.nameLocation.column, length: vd.declName.length, tokenType: 8, modifiers: mods };
			tokens.push(tok);
		}
		if (vd.initializer != null) sgCollectTokensInNode(ctx, vd.initializer, tokens);
		return;
	}

	if (node.kind == NodeKind.InterfaceDecl || node.kind == NodeKind.StructDecl) {
		const ifd = node.data as InterfaceDeclData;
		if (ifd.interfaceName.length > 0 && ifd.nameLocation != null) {
			const tok: SgSemanticToken = { line: ifd.nameLocation.line, col: ifd.nameLocation.column, length: ifd.interfaceName.length, tokenType: 4, modifiers: 1 };
			tokens.push(tok);
		}
		return;
	}

	if (node.kind == NodeKind.EnumDecl) {
		const ed = node.data as EnumDeclData;
		if (ed.enumName.length > 0 && ed.nameLocation != null) {
			const tok: SgSemanticToken = { line: ed.nameLocation.line, col: ed.nameLocation.column, length: ed.enumName.length, tokenType: 3, modifiers: 1 };
			tokens.push(tok);
		}
		return;
	}

	if (node.kind == NodeKind.ClassDecl) {
		const cd = node.data as ClassDeclData;
		if (cd.className.length > 0 && cd.nameLocation != null) {
			const tok: SgSemanticToken = { line: cd.nameLocation.line, col: cd.nameLocation.column, length: cd.className.length, tokenType: 2, modifiers: 1 };
			tokens.push(tok);
		}
		for (let ci = 0; ci < cd.classBody.length; ci = ci + 1) {
			sgCollectTokensInNode(ctx, cd.classBody[ci], tokens);
		}
		return;
	}

	if (node.kind == NodeKind.ActorDecl) {
		const ad = node.data as ActorDeclData;
		if (ad.actorName.length > 0 && ad.nameLocation != null) {
			const tok: SgSemanticToken = { line: ad.nameLocation.line, col: ad.nameLocation.column, length: ad.actorName.length, tokenType: 2, modifiers: 1 };
			tokens.push(tok);
		}
		for (let ai = 0; ai < ad.actorBody.length; ai = ai + 1) {
			sgCollectTokensInNode(ctx, ad.actorBody[ai], tokens);
		}
		return;
	}

	if (node.kind == NodeKind.TypeAliasDecl) {
		const td = node.data as TypeAliasDeclData;
		if (td.aliasName.length > 0 && td.nameLocation != null) {
			const tok: SgSemanticToken = { line: td.nameLocation.line, col: td.nameLocation.column, length: td.aliasName.length, tokenType: 1, modifiers: 1 };
			tokens.push(tok);
		}
		return;
	}

	// CallExpr: if callee is MemberExpr, emit method (not property) for the property name
	if (node.kind == NodeKind.CallExpr) {
		const ce = node.data as CallExprData;
		if (ce.callee != null && ce.callee.kind == NodeKind.MemberExpr) {
			const me = ce.callee.data as MemberExprData;
			sgCollectTokensInNode(ctx, me.object, tokens);
			if (me.property.length > 0) {
				const ceLoc = ce.callee.location;
				const tok: SgSemanticToken = { line: ceLoc.line, col: ceLoc.column + 1, length: me.property.length, tokenType: 13, modifiers: 0 };
				tokens.push(tok);
			}
		} else {
			sgCollectTokensInNode(ctx, ce.callee, tokens);
		}
		// Recurse into arguments
		let ai = 0;
		while (ai < ce.arguments.length) {
			sgCollectTokensInNode(ctx, ce.arguments[ai], tokens);
			ai = ai + 1;
		}
		return;
	}

	// MemberExpr: recurse into object, emit token for property name
	if (node.kind == NodeKind.MemberExpr) {
		const me = node.data as MemberExprData;
		sgCollectTokensInNode(ctx, me.object, tokens);
		if (me.property.length > 0) {
			// loc is at the ".", property starts right after
			const tok: SgSemanticToken = { line: loc.line, col: loc.column + 1, length: me.property.length, tokenType: 9, modifiers: 0 };
			tokens.push(tok);
		}
		return;
	}

	if (node.kind == NodeKind.ImportDecl) return;

	// ExternDecl: skip — tree-sitter handles extern keyword highlighting.
	if (node.kind == NodeKind.ExternDecl) return;

	// Compound nodes — recurse into children
	sgCollectTokensCompound(ctx, node, tokens);
}

function sgCollectTokensCompound(ctx: CheckerContext, node: Node, tokens: SgSemanticToken[]): void {
	forEachChild(node, (child: Node): void => {
		sgCollectTokensInNode(ctx, child, tokens);
	});
}

// Sort tokens by (line, col) for delta encoding — insertion sort
export function sgSortTokens(tokens: SgSemanticToken[]): void {
	let i = 1;
	while (i < tokens.length) {
		const t = tokens[i];
		let j = i - 1;
		while (j >= 0) {
			const tj = tokens[j];
			if (tj.line < t.line) break;
			if (tj.line == t.line && tj.col <= t.col) break;
			tokens[j + 1] = tokens[j];
			j = j - 1;
		}
		tokens[j + 1] = t;
		i = i + 1;
	}
}

// ===== Symbol Reference Index =====

export interface SgSymbolRef {
	name: string;
	line: int32;
	col: int32;
	nameLen: number;
	isDecl: boolean;
}

// ===== Tests =====
test "number" { assert sgTypeToString(numberType()) == "number"; }

test "string" { assert sgTypeToString(stringType()) == "string"; }

test "boolean" { assert sgTypeToString(booleanType()) == "boolean"; }

test "void" { assert sgTypeToString(voidType()) == "void"; }

test "null" { assert sgTypeToString(nullType()) == "null"; }

test "never" { assert sgTypeToString(neverType()) == "never"; }

test "error" { assert sgTypeToString(errorType()) == "error"; }

import { createArray, createFunction, createEnum, createStruct, createResult, createVar, createOutVar } from "./types";
test "array" {
	const t = createArray(numberType());
	assert sgTypeToString(t) == "number[]";
}

test "function no params" {
	const params: Type[] = [];
	const names: string[] = [];
	const t = createFunction(params, names, voidType());
	assert sgTypeToString(t) == "() => void";
}

test "function with params" {
	const params: Type[] = [numberType(), stringType()];
	const names: string[] = ["a", "b"];
	const t = createFunction(params, names, booleanType());
	assert sgTypeToString(t) == "(a: number, b: string) => boolean";
}

test "enum" {
	const members: string[] = ["A", "B"];
	const t = createEnum("Color", members);
	assert sgTypeToString(t) == "Color";
}

test "named object" {
	const propNames: string[] = ["x", "y"];
	const propTypes: Unowned<Type>[] = [numberType(), numberType()];
	const t = createStruct("Point", propNames, propTypes, true);
	assert sgTypeToString(t) == "Point";
}

test "result" {
	const t = createResult(numberType(), stringType());
	assert sgTypeToString(t) == "Result<number, string>";
}

test "format variable hover" {
	const loc = makeLoc(1, 0);
	const suggest: SgSuggest = {
		sym: null, name: "count", kind: SymbolKind.Variable, symType: numberType(),
		location: loc, modulePath: "", containerName: "",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: false, isMutable: false, usageCount: 0,
	};
	const hover = sgFormatHover(suggest);
	assert hover == "```metascript\nconst count: number\n```";
}

test "format function hover" {
	const loc = makeLoc(1, 0);
	const params: Type[] = [stringType()];
	const names: string[] = ["s"];
	const fnType = createFunction(params, names, voidType());
	const suggest: SgSuggest = {
		sym: null, name: "greet", kind: SymbolKind.Function, symType: fnType,
		location: loc, modulePath: "", containerName: "",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: false, isMutable: false, usageCount: 0,
	};
	const hover = sgFormatHover(suggest);
	assert hover == "```metascript\nfunction greet(s: string): void\n```";
}

test "hover and signature help name a ref parameter ref and an out parameter out" {
	const fnType = createFunction([createVar(numberType()), createOutVar(numberType())], ["a", "b"], voidType());
	const suggest: SgSuggest = {
		sym: null, name: "fill", kind: SymbolKind.Function, symType: fnType,
		location: makeLoc(1, 0), modulePath: "", containerName: "",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: false, isMutable: false, usageCount: 0,
	};
	const hover = sgFormatHover(suggest);
	assert hover == "```metascript\nfunction fill(ref a: number, out b: number): void\n```", hover;
	const info = sgBuildSignatureInfo("fill", fnType);
	assert info.label == "fill(ref a: number, out b: number): void", info.label;
	assert info.paramLabels[0] == "ref a: number" && info.paramLabels[1] == "out b: number", info.paramLabels.join(" | ");
}

test "format interface hover" {
	const loc = makeLoc(1, 0);
	const suggest: SgSuggest = {
		sym: null, name: "Point", kind: SymbolKind.Interface, symType: noneType(),
		location: loc, modulePath: "", containerName: "",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: false, isMutable: false, usageCount: 0,
	};
	assert sgFormatHover(suggest) == "```metascript\ninterface Point\n```";
}

test "format class hover" {
	const loc = makeLoc(1, 0);
	const suggest: SgSuggest = {
		sym: null, name: "Vec", kind: SymbolKind.Class, symType: noneType(),
		location: loc, modulePath: "", containerName: "",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: false, isMutable: false, usageCount: 0,
	};
	assert sgFormatHover(suggest) == "```metascript\nclass Vec\n```";
}

test "format enum hover" {
	const loc = makeLoc(1, 0);
	const suggest: SgSuggest = {
		sym: null, name: "Color", kind: SymbolKind.Enum, symType: noneType(),
		location: loc, modulePath: "", containerName: "",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: false, isMutable: false, usageCount: 0,
	};
	assert sgFormatHover(suggest) == "```metascript\nenum Color\n```";
}

test "format type alias hover" {
	const loc = makeLoc(1, 0);
	const suggest: SgSuggest = {
		sym: null, name: "Id", kind: SymbolKind.TypeAlias, symType: numberType(),
		location: loc, modulePath: "", containerName: "",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: false, isMutable: false, usageCount: 0,
	};
	assert sgFormatHover(suggest) == "```metascript\ntype Id = number\n```";
}

test "format let variable hover" {
	const loc = makeLoc(1, 0);
	const suggest: SgSuggest = {
		sym: null, name: "x", kind: SymbolKind.Variable, symType: stringType(),
		location: loc, modulePath: "", containerName: "",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: false, isMutable: true, usageCount: 0,
	};
	assert sgFormatHover(suggest) == "```metascript\nlet x: string\n```";
}

test "format parameter hover" {
	const loc = makeLoc(1, 0);
	const suggest: SgSuggest = {
		sym: null, name: "name", kind: SymbolKind.Parameter, symType: stringType(),
		location: loc, modulePath: "", containerName: "",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: false, isMutable: false, usageCount: 0,
	};
	assert sgFormatHover(suggest) == "```metascript\n(parameter) name: string\n```";
}

test "format property hover" {
	const loc = makeLoc(1, 0);
	const suggest: SgSuggest = {
		sym: null, name: "x", kind: SymbolKind.Property, symType: numberType(),
		location: loc, modulePath: "", containerName: "",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: false, isMutable: false, usageCount: 0,
	};
	assert sgFormatHover(suggest) == "```metascript\n(property) x: number\n```";
}

test "format property hover with container" {
	const loc = makeLoc(1, 0);
	const suggest: SgSuggest = {
		sym: null, name: "name", kind: SymbolKind.Property, symType: stringType(),
		location: loc, modulePath: "", containerName: "Person",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: false, isMutable: false, usageCount: 0,
	};
	assert sgFormatHover(suggest) == "```metascript\n(property) Person.name: string\n```";
}

test "format method hover" {
	const loc = makeLoc(1, 0);
	const params: Type[] = [stringType()];
	const names: string[] = ["item"];
	const fnType = createFunction(params, names, voidType());
	const suggest: SgSuggest = {
		sym: null, name: "push", kind: SymbolKind.Method, symType: fnType,
		location: loc, modulePath: "", containerName: "",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: false, isMutable: false, usageCount: 0,
	};
	assert sgFormatHover(suggest) == "```metascript\n(method) push(item: string): void\n```";
}

test "format method hover with container" {
	const loc = makeLoc(1, 0);
	const params: Type[] = [stringType()];
	const names: string[] = ["value"];
	const fnType = createFunction(params, names, voidType());
	const suggest: SgSuggest = {
		sym: null, name: "log", kind: SymbolKind.Method, symType: fnType,
		location: loc, modulePath: "", containerName: "console",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: false, isMutable: false, usageCount: 0,
	};
	assert sgFormatHover(suggest) == "```metascript\n(method) console.log(value: string): void\n```";
}

test "null suggest returns empty" {
	const sg = null as unknown as SgSuggest;
	assert sgFormatHover(sg) == "";
}

test "empty errors" {
	const pr = parseSource("const x = 1;", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const diags = sgCollectDiagnostics(ctx);
	assert diags.length == 0;
}

test "cursor strictly inside the quotes is the StringLiteral context" {
	const pr = parseSource("const s = \"ab\";", createDefineTable());
	if (!pr.ok) { assert false; return; }
	assert sgDetectCompletionContext(pr.value, 1, 12) == SgCompletionKind.StringLiteral;
	assert sgDetectCompletionContext(pr.value, 1, 14) == SgCompletionKind.StringLiteral;
	assert sgDetectCompletionContext(pr.value, 1, 11) != SgCompletionKind.StringLiteral;
	assert sgDetectCompletionContext(pr.value, 1, 15) != SgCompletionKind.StringLiteral;
}

test "dot triggers MemberAccess" {
	// "foo.b" — cursor at col 5 (after 'b'). AST has MemberExpr at dot.
	const src1 = "foo.b";
	const pr1 = parseSource(src1, createDefineTable());
	const prog1 = pr1.ok ? pr1.value : null as unknown as Node;
	assert sgDetectCompletionContext(prog1, 1, 5) == SgCompletionKind.MemberAccess;
}

test "dot with no prefix" {
	// "foo." — cursor at col 4 (right after '.'). AST has MemberExpr with property=""
	const src2 = "foo.";
	const pr2 = parseSourceLenient(src2, createDefineTable());
	const prog2 = pr2.ok ? pr2.value : null as unknown as Node;
	assert sgDetectCompletionContext(prog2, 1, 4) == SgCompletionKind.MemberAccess;
}

test "colon triggers TypeAnnotation" {
	// "const x: num = 1;" — cursor at col 10 (on "num"). AST has typeExpr on VariableDecl.
	const src3 = "const x: num = 1;";
	const pr3 = parseSource(src3, createDefineTable());
	const prog3 = pr3.ok ? pr3.value : null as unknown as Node;
	assert sgDetectCompletionContext(prog3, 1, 10) == SgCompletionKind.TypeAnnotation;
}

test "type annotation after import - incomplete" {
	// User is typing: deleted old type, typing new one. No semicolon, no initializer.
	const src = "import { BuildConfig } from \"std/build\";\n\nconst fmtConfig: Fmt\n\nconst config: BuildConfig = {\n  entry: \"./src/index\",\n};\n\nexport default config;\n";
	const pr = parseSource(src, createDefineTable());
	if (pr.ok) {
		const kind = sgDetectCompletionContext(pr.value, 3, 21);
		assert kind != SgCompletionKind.ImportName;
		assert kind != SgCompletionKind.ImportPath;
	} else {
		// Even if parse fails, try lenient parse
		assert true; // parse failed — check manually
	}
}

test "type annotation after import - with semicolon" {
	const src = "import { BuildConfig } from \"std/build\";\n\nconst fmtConfig: Fmt;\n\nconst config: BuildConfig = {\n  entry: \"./src/index\",\n};\n\nexport default config;\n";
	const pr = parseSource(src, createDefineTable());
	if (pr.ok) {
		const kind = sgDetectCompletionContext(pr.value, 3, 21);
		assert kind != SgCompletionKind.ImportName;
		assert kind != SgCompletionKind.ImportPath;
	}
}

test "bare identifier" {
	// "con" — cursor at col 3
	const src4 = "con";
	const pr4 = parseSource(src4, createDefineTable());
	const prog4 = pr4.ok ? pr4.value : null as unknown as Node;
	assert sgDetectCompletionContext(prog4, 1, 3) == SgCompletionKind.Identifier;
}

test "start of line" {
	const src5 = "x";
	const pr5 = parseSource(src5, createDefineTable());
	const prog5 = pr5.ok ? pr5.value : null as unknown as Node;
	assert sgDetectCompletionContext(prog5, 1, 0) == SgCompletionKind.Identifier;
}

test "extracts prefix" { assert sgGetPrefix("foo.bar", 1, 7) == "bar"; }

test "no prefix after dot" { assert sgGetPrefix("foo.", 1, 4) == ""; }

test "whole word" { assert sgGetPrefix("hello", 1, 5) == "hello"; }

test "empty at start" { assert sgGetPrefix("x", 1, 0) == ""; }

test "prefix with underscore" { assert sgGetPrefix("my_var", 1, 6) == "my_var"; }

test "second line" { assert sgGetPrefix("abc\ndef", 2, 3) == "def"; }

test "finds top-level symbols" {
	const pr = parseSource("const abc = 1;\nconst abd = 2;\nconst xyz = 3;", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const candidates = sgGetCompletionCandidates(ctx, SgCompletionKind.Identifier, "ab", null);
	assert candidates.length >= 2;
}

test "empty prefix returns all" {
	const pr = parseSource("const a = 1;\nconst b = 2;", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const candidates = sgGetCompletionCandidates(ctx, SgCompletionKind.Identifier, "", null);
	assert candidates.length >= 2;
}

test "no match returns empty" {
	const pr = parseSource("const abc = 1;", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const candidates = sgGetCompletionCandidates(ctx, SgCompletionKind.Identifier, "zzz", null);
	assert candidates.length == 0;
}

test "only returns types" {
	const pr = parseSource("interface Foo { x: number; }\nconst y = 1;", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const candidates = sgGetCompletionCandidates(ctx, SgCompletionKind.TypeAnnotation, "", null);
	// Should include Foo (interface) but not y (variable)
	let hasFoo = false;
	let hasY = false;
	for (let i = 0; i < candidates.length; i = i + 1) {
		if (candidates[i].name == "Foo") hasFoo = true;
		if (candidates[i].name == "y") hasY = true;
	}
	assert hasFoo;
	assert !hasY;
}

test "object properties" {
	const propNames: string[] = ["x", "y", "z"];
	const propTypes: Unowned<Type>[] = [numberType(), numberType(), stringType()];
	const objType = createStruct("Point", propNames, propTypes, true);
	const pr = parseSource("const a = 1;", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const candidates = sgGetCompletionCandidates(ctx, SgCompletionKind.MemberAccess, "", objType);
	let hasX = false;
	let hasY = false;
	let hasZ = false;
	for (const c of candidates) {
		if (c.name == "x") hasX = true;
		if (c.name == "y") hasY = true;
		if (c.name == "z") hasZ = true;
	}
	assert hasX;
	assert hasY;
	assert hasZ;
}

test "object properties with prefix" {
	const propNames: string[] = ["xPos", "yPos", "name"];
	const propTypes: Unowned<Type>[] = [numberType(), numberType(), stringType()];
	const objType = createStruct("Obj", propNames, propTypes, true);
	const pr = parseSource("const a = 1;", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const candidates = sgGetCompletionCandidates(ctx, SgCompletionKind.MemberAccess, "x", objType);
	assert candidates.length == 1;
	assert candidates[0].name == "xPos";
}

test "enum members" {
	const members: string[] = ["Red", "Green", "Blue"];
	const enumType = createEnum("Color", members);
	const pr = parseSource("const a = 1;", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const candidates = sgGetCompletionCandidates(ctx, SgCompletionKind.MemberAccess, "", enumType);
	let hasRed = false;
	let hasGreen = false;
	let hasBlue = false;
	for (const c of candidates) {
		if (c.name == "Red") hasRed = true;
		if (c.name == "Green") hasGreen = true;
		if (c.name == "Blue") hasBlue = true;
	}
	assert hasRed;
	assert hasGreen;
	assert hasBlue;
}

test "null receiver returns empty" {
	const pr = parseSource("const a = 1;", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const candidates = sgGetCompletionCandidates(ctx, SgCompletionKind.MemberAccess, "", null);
	assert candidates.length == 0;
}

test "exact prefix" { assert sgPrefixMatch("ab", "abc") == 2; }

test "substring" { assert sgPrefixMatch("bc", "abcd") == 1; }

test "no match" { assert sgPrefixMatch("zz", "abc") == 0; }

test "case insensitive prefix" { assert sgPrefixMatch("AB", "abcde") == 2; }

test "empty prefix" { assert sgPrefixMatch("", "anything") == 2; }

test "prefix before substr" {
	const pr = parseSource("const abcdef = 1;\nconst xyzabc = 2;", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const candidates = sgGetCompletionCandidates(ctx, SgCompletionKind.Identifier, "abc", null);
	assert candidates.length == 2;
	// abcdef (prefix match) should come before xyzabc (substr match)
	assert candidates[0].name == "abcdef";
	assert candidates[1].name == "xyzabc";
}

test "inner scope before outer" {
	const pr = parseSource("const outer = 1;\nfunction f() { const inner = 2; }", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const candidates = sgGetCompletionCandidates(ctx, SgCompletionKind.Identifier, "", null);
	// inner scope (depth 0) should rank before outer scope (depth > 0)
	// At least both should be present
	assert candidates.length >= 2;
	// First items should have lower scopeDepth
	if (candidates.length >= 2) {
		assert candidates[0].scopeDepth <= candidates[1].scopeDepth;
	}
}

test "a name the file uses more often ranks before one it uses less" {
	const pr = parseSource("const rare = 1;\nconst busy = 2;\nconst sum = busy + busy + busy + rare;", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const names: string[] = [];
	for (const candidate of sgGetCompletionCandidates(ctx, SgCompletionKind.Identifier, "", null)) names.push(candidate.name);
	assert names.indexOf("busy") >= 0 && names.indexOf("busy") < names.indexOf("rare"), names.join(" ");
}

test "listing the names in scope stays linear in the file's symbol uses" {
	const lines: string[] = ["const seed = 1;"];
	const uses = " + seed".repeat(11);
	for (let i = 1000; i < 7000; i += 1) lines.push(`const v${i} = seed${uses};`);
	const pr = parseSource(lines.join("\n"), createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const started = performance.now();
	const candidates = sgGetCompletionCandidates(ctx, SgCompletionKind.Identifier, "", null);
	const elapsed = performance.now() - started;
	assert candidates.length >= 6001 && candidates[0].name == "seed", `${candidates.length} candidates, first ${candidates[0].name}`;
	assert elapsed < 2000, `${candidates.length} candidates over ${ctx.symRecords.length} symbol records took ${elapsed} ms`;
}

test "collects function and variable" {
	const pr = parseSource("function foo() { return 1; }\nconst x = 1;", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const symbols = sgCollectSymbolsInFile(ctx, pr.value);
	assert symbols.length == 2;
	assert symbols[0].name == "foo";
	assert symbols[0].kind == SymbolKind.Function;
	assert symbols[1].name == "x";
	assert symbols[1].kind == SymbolKind.Variable;
}

test "collects interface and enum" {
	const pr = parseSource("interface Point { x: number; }\nenum Color { Red, Green }", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const symbols = sgCollectSymbolsInFile(ctx, pr.value);
	assert symbols.length == 2;
	assert symbols[0].name == "Point";
	assert symbols[0].kind == SymbolKind.Interface;
	assert symbols[1].name == "Color";
	assert symbols[1].kind == SymbolKind.Enum;
}

test "unwraps export decl" {
	const pr = parseSource("export function bar() { return 1; }", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const symbols = sgCollectSymbolsInFile(ctx, pr.value);
	assert symbols.length == 1;
	assert symbols[0].name == "bar";
}

test "empty program" {
	const pr = parseSource("", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const symbols = sgCollectSymbolsInFile(ctx, pr.value);
	assert symbols.length == 0;
}

test "collects test blocks" {
	const pr = parseSource("test \"adds two numbers\" { assert 1 === 1; }", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const symbols = sgCollectSymbolsInFile(ctx, pr.value);
	assert symbols.length == 1;
	assert symbols[0].name == "adds two numbers";
	assert symbols[0].kind == SymbolKind.Function;
}

test "collects extern decl" {
	const pr = parseSource("extern function puts(s: cstring): int32 from \"puts\";", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const symbols = sgCollectSymbolsInFile(ctx, pr.value);
	assert symbols.length == 1;
	assert symbols[0].name == "puts";
	assert symbols[0].kind == SymbolKind.Function;
}

test "collects destructuring bindings" {
	const pr = parseSource("interface P { a: int32; b: int32; }\nconst p: P = { a: 1, b: 2 };\nconst { a, b } = p;", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const symbols = sgCollectSymbolsInFile(ctx, pr.value);
	assert symbols.length == 4;
	assert symbols[2].name == "a";
	assert symbols[2].kind == SymbolKind.Variable;
	assert symbols[3].name == "b";
	assert !symbols[3].isMutable;
}

test "collects macro and converter" {
	const pr = parseSource("macro twice(a: int32): int32 { return a; }\nconverter toInt(n: Node): int32 { return 0; }", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const symbols = sgCollectSymbolsInFile(ctx, pr.value);
	assert symbols.length == 2;
	assert symbols[0].name == "twice";
	assert symbols[0].kind == SymbolKind.Macro;
	assert symbols[0].detail.slice(0, 5) == "macro";
	assert symbols[1].name == "toInt";
	assert symbols[1].detail.slice(0, 9) == "converter";
}

test "unwraps decorated decl" {
	const pr = parseSource("@derive(Eq)\nstruct Point { x: int32; }", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const symbols = sgCollectSymbolsInFile(ctx, pr.value);
	assert symbols.length == 1;
	assert symbols[0].name == "Point";
	assert symbols[0].kind == SymbolKind.Struct;
}

test "function with params" {
	const params: Type[] = [numberType(), stringType()];
	const names: string[] = ["line", "msg"];
	const fnType = createFunction(params, names, voidType());
	const sym = makeSymbol("log", SymbolKind.Function, fnType, false);
	const sigs = sgFormatSignature(sym);
	assert sigs.length == 1;
	assert sigs[0].label == "log(line: number, msg: string): void";
	assert sigs[0].paramLabels.length == 2;
}

test "function no params" {
	const params: Type[] = [];
	const names: string[] = [];
	const fnType = createFunction(params, names, booleanType());
	const sym = makeSymbol("check", SymbolKind.Function, fnType, false);
	const sigs = sgFormatSignature(sym);
	assert sigs.length == 1;
	assert sigs[0].label == "check(): boolean";
	assert sigs[0].paramLabels.length == 0;
}

test "null symbol returns empty" {
	const nullSym: Symbol | null = null;
	const sigs = sgFormatSignature(nullSym);
	assert sigs.length == 0;
}

test "non-function symbol returns empty" {
	const sym = makeSymbol("x", SymbolKind.Variable, numberType(), false);
	const sigs = sgFormatSignature(sym);
	assert sigs.length == 0;
}

test "simple call" { assert sgGetCalleeAtCursor("foo(x", 1, 4) == "foo"; }

test "call with space before paren" { assert sgGetCalleeAtCursor("foo (x", 1, 5) == "foo"; }

test "nested call — inner" { assert sgGetCalleeAtCursor("foo(bar(x", 1, 8) == "bar"; }

test "not inside call returns empty" { assert sgGetCalleeAtCursor("hello", 1, 3) == ""; }

test "after comma" { assert sgGetCalleeAtCursor("add(1, 2", 1, 7) == "add"; }

test "first param" {
	// foo(| — cursor just after (
	assert sgCountActiveParam("foo(x", 1, 4) == 0;
}

test "second param" {
	// foo(a, | — cursor after comma
	assert sgCountActiveParam("foo(a, b", 1, 7) == 1;
}

test "third param" { assert sgCountActiveParam("foo(a, b, c", 1, 10) == 2; }

test "nested parens ignored" {
	// foo(bar(1, 2), | — inner commas don't count
	assert sgCountActiveParam("foo(bar(1, 2), x", 1, 15) == 1;
}

test "type hint for untyped variable" {
	const src = "const x = 42;";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const hints = sgCollectInlayHints(ctx, pr.value, 1, 10);
	assert hints.length == 1;
	assert hints[0].label == ": int32";
	assert hints[0].hintKind == SgInlayHintKind.Type;
}

test "no hint for explicitly typed variable" {
	const src = "const x: number = 42;";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const hints = sgCollectInlayHints(ctx, pr.value, 1, 10);
	assert hints.length == 0;
}

test "parameter hints at call site" {
	const src = "function add(a: number, b: number): number { return a + b; }\nconst r = add(1, 2);";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const hints = sgCollectInlayHints(ctx, pr.value, 1, 10);
	// Should have: type hint for r + param hints a: and b:
	let typeHints = 0;
	let paramHints = 0;
	for (let j = 0; j < hints.length; j = j + 1) {
		if (hints[j].hintKind == SgInlayHintKind.Type) { typeHints = typeHints + 1; }
		if (hints[j].hintKind == SgInlayHintKind.Parameter) { paramHints = paramHints + 1; }
	}
	assert typeHints >= 1;  // r: number
	assert paramHints == 2;  // a: 1, b: 2
}

test "skip param hint when arg matches param name" {
	const src = "function foo(x: number): void {}\nconst x = 5;\nfoo(x);";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const hints = sgCollectInlayHints(ctx, pr.value, 1, 10);
	// x matches param name "x" — no param hint, just type hint for x
	let paramHints = 0;
	for (let j = 0; j < hints.length; j = j + 1) {
		if (hints[j].hintKind == SgInlayHintKind.Parameter) { paramHints = paramHints + 1; }
	}
	assert paramHints == 0;
}

// Helper for the leftmost-position tests below: returns the column of the
// parameter hint matching `paramName` on the given line, or -1 if not found.
function sgFindParamHintCol(hints: SgInlayHint[], line: int32, paramName: string): number {
	for (let i = 0; i < hints.length; i = i + 1) {
		const h = hints[i];
		if (h.hintKind != SgInlayHintKind.Parameter) continue;
		if (h.line != line) continue;
		if (h.label != paramName + ":") continue;
		return h.col;
	}
	return -1;
}

test "param hint position — CallExpr arg lands at callee, not at lparen" {
	// foo(bar(1)); → hint `x:` for bar(1) must be at col of `bar`, not `(`
	const src = "function foo(x: number): void {}\nfunction bar(y: number): number { return y; }\nfoo(bar(1));";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const hints = sgCollectInlayHints(ctx, pr.value, 1, 10);
	const col = sgFindParamHintCol(hints, 3, "x");
	// Source: "foo(bar(1));" — `bar` starts at col 5 (1-based)
	assert col == 5;
}

test "param hint position — MemberExpr arg lands at object" {
	// foo(a.b); → hint at col of `a`, not `.`
	const src = "function foo(x: number): void {}\nconst a = { b: 1 };\nfoo(a.b);";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const hints = sgCollectInlayHints(ctx, pr.value, 1, 10);
	const col = sgFindParamHintCol(hints, 3, "x");
	// "foo(a.b);" — `a` at col 5
	assert col == 5;
}

test "param hint position — ArrayAccess arg lands at array" {
	// foo(a[0]); → hint at col of `a`, not `[`
	const src = "function foo(x: number): void {}\nconst a = [1, 2];\nfoo(a[0]);";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const hints = sgCollectInlayHints(ctx, pr.value, 1, 10);
	const col = sgFindParamHintCol(hints, 3, "x");
	assert col == 5;
}

test "param hint position — BinaryExpr arg lands at left" {
	// foo(a + b); → hint at col of `a`, not `+`
	const src = "function foo(x: number): void {}\nconst a = 1;\nconst b = 2;\nfoo(a + b);";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const hints = sgCollectInlayHints(ctx, pr.value, 1, 10);
	const col = sgFindParamHintCol(hints, 4, "x");
	assert col == 5;
}

test "param hint position — ConditionalExpr arg lands at condition" {
	// foo(c ? 1 : 2); → hint at col of `c`, not `?`
	const src = "function foo(x: number): void {}\nconst c = true;\nfoo(c ? 1 : 2);";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const hints = sgCollectInlayHints(ctx, pr.value, 1, 10);
	const col = sgFindParamHintCol(hints, 3, "x");
	assert col == 5;
}

test "param hint position — TypeAssertion arg lands at expr" {
	// foo(v as number); → hint at col of `v`, not `as`
	const src = "function foo(x: number): void {}\nconst v: number = 1;\nfoo(v as number);";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const hints = sgCollectInlayHints(ctx, pr.value, 1, 10);
	const col = sgFindParamHintCol(hints, 3, "x");
	assert col == 5;
}

test "param hint position — UpdateExpr postfix arg lands at operand" {
	// foo(v++); → hint at col of `v`, not `++` (which is right of operand)
	// Note: prefix `++v` already has operator at leftmost — only postfix needs walking.
	const src = "function foo(x: number): void {}\nlet v = 1;\nfoo(v++);";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const hints = sgCollectInlayHints(ctx, pr.value, 1, 10);
	const col = sgFindParamHintCol(hints, 3, "x");
	assert col == 5;
}

// ===== Doc Comment Tests =====

test "doc comment JSDoc single-line" {
	const src = "/** Adds two numbers. */\nfunction add(x: number): number { return x; }";
	const comment = sgExtractDocComment(src, 2);
	assert comment == "Adds two numbers.";
}

test "doc comment none" {
	const src = "const x = 1;\nfunction baz(): void {}";
	const comment = sgExtractDocComment(src, 2);
	assert comment == "";
}

test "doc comment first line no crash" {
	const src = "function first(): void {}";
	const comment = sgExtractDocComment(src, 1);
	assert comment == "";
}

test "doc comment // not supported" {
	const src = "// Not a doc comment\nfunction foo(): void {}";
	const comment = sgExtractDocComment(src, 2);
	assert comment == "";
}

test "doc comment JSDoc single-line" {
	const src = "/** Adds two numbers. */\nfunction add(x: number): number { return x; }";
	const comment = sgExtractDocComment(src, 2);
	assert comment == "Adds two numbers.";
}

test "doc comment JSDoc multi-line" {
	const src = "/**\n * Parses the input string.\n * @param text A valid string.\n * @returns The parsed value.\n */\nfunction parse(text: string): number { return 0; }";
	const comment = sgExtractDocComment(src, 6);
	assert comment == "Parses the input string.\n@param text A valid string.\n@returns The parsed value.";
}

test "doc comment after non-ASCII text keeps its own words" {
	const src = "const café = \"crème\";\n/** Adds two numbers. */\nfunction add(x: number): number { return x; }";
	assert sgExtractDocComment(src, 3) == "Adds two numbers.";
}

test "doc comment with non-ASCII words keeps every line whole" {
	const src = "// ünïcödé\n/**\n * Đọc dữ liệu.\n * @param text chuỗi vào.\n */\nfunction parse(text: string): number { return 0; }";
	assert sgExtractDocComment(src, 6) == "Đọc dữ liệu.\n@param text chuỗi vào.";
}

test "import path after non-ASCII text on the line" {
	const src = "const ö = 1; import { x } from \"std/bu";
	assert sgExtractImportPath(src, 1, src.byteLength + 1) == "std/bu";
}

test "doc comment JSDoc empty body" {
	const src = "/** */\nfunction noop(): void {}";
	const comment = sgExtractDocComment(src, 2);
	assert comment == "";
}

test "sgFormatHoverDoc with doc comment" {
	const suggest: SgSuggest = {
		sym: null, name: "foo", kind: SymbolKind.Function,
		symType: noneType(), location: makeLoc(1, 0),
		modulePath: "", containerName: "",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: true, isMutable: false, usageCount: 0,
	};
	const doc = sgFormatHoverDoc(suggest, "A useful function");
	assert doc == "A useful function";
}

test "sgFormatHoverDoc no comment" {
	const suggest: SgSuggest = {
		sym: null, name: "bar", kind: SymbolKind.Variable,
		symType: noneType(), location: makeLoc(1, 0),
		modulePath: "", containerName: "",
		prefixScore: 0, scopeDepth: 0, sortText: "", contextFit: false,
		isExported: false, isMutable: false, usageCount: 0,
	};
	const doc = sgFormatHoverDoc(suggest, "");
	assert doc == "";
}

// ===== Import Source + Exported Decl Tests =====

test "find import source" {
	const src = "import { add } from \"./math\";\nconst x = add(1);";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	assert sgFindImportSource(pr.value, "add") == "./math";
}

test "find import source not found" {
	const src = "import { add } from \"./math\";";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	assert sgFindImportSource(pr.value, "unknown") == "";
}

test "find exported decl function" {
	const src = "export function add(x: number): number { return x; }";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const loc = sgFindExportedDecl(pr.value, "add");
	assert loc.line > 0;
}

test "find exported decl not found" {
	const src = "function add(x: number): number { return x; }";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const loc = sgFindExportedDecl(pr.value, "unknown");
	assert loc.line == 0;
}

test "exception hint for function returning Result" {
	// No explicit return type annotation — hint fills inferred Result<_, string>
	const src = "function parse(s: string) { return Result.ok(1) as Result<number, string>; }";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const hints = sgCollectInlayHints(ctx, pr.value, 1, 10);
	let exceptionCount = 0;
	for (let i = 0; i < hints.length; i = i + 1) {
		if (hints[i].hintKind == SgInlayHintKind.Exception) exceptionCount = exceptionCount + 1;
	}
	assert exceptionCount >= 1;
}

test "no exception hint when return type explicitly annotated" {
	// Explicit Result<T,E> annotation — hint would be redundant, must skip
	const src = "function parse(s: string): Result<number, string> { return Result.ok(1); }";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const hints = sgCollectInlayHints(ctx, pr.value, 1, 10);
	let exceptionCount = 0;
	for (let i = 0; i < hints.length; i = i + 1) {
		if (hints[i].hintKind == SgInlayHintKind.Exception) exceptionCount = exceptionCount + 1;
	}
	assert exceptionCount == 0;
}

test "no exception hint for non-Result function" {
	const src = "function add(a: number, b: number): number { return a + b; }";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const hints = sgCollectInlayHints(ctx, pr.value, 1, 10);
	let exceptionCount = 0;
	for (let i = 0; i < hints.length; i = i + 1) {
		if (hints[i].hintKind == SgInlayHintKind.Exception) exceptionCount = exceptionCount + 1;
	}
	assert exceptionCount == 0;
}

test "enum member access records symbol" {
	const src = "enum Color { Red, Green, Blue }\nconst c = Color.Green;";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	// Line 2 (1-based), cursor on "Green" — the dot is at col after "Color"
	// Color starts at col 10 on line 2, dot at col 15, Green at col 16
	const suggest = sgQueryAtPosition(ctx, 2, 17);
	assert suggest != null;
	assert suggest.name == "Green";
	assert suggest.kind == SymbolKind.EnumMember;
	assert suggest.containerName == "Color";
}

test "enum type in member access records symbol" {
	const src = "enum Color { Red, Green, Blue }\nconst c = Color.Green;";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	// Cursor on "Color" in "Color.Green" (col 11 = C, within [11, 16))
	const suggest = sgQueryAtPosition(ctx, 2, 11);
	assert suggest != null;
	assert suggest.name == "Color";
	assert suggest.kind == SymbolKind.Enum;
}

test "enum member in match all recorded and queryable" {
	// Tab-indented like real code. Tab = 1 column in our lexer.
	const src = "enum K { A, B, C, D }\nfunction f(k: K): number { return match (k) {\n\tK.A => 1,\n\tK.B | K.C => 2,\n\tK.D => 3,\n\t_ => 0,\n}; }";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	// Verify all 4 members recorded as EnumMember
	let countEnum = 0;
	if (ctx.symRecords != null) {
		for (let i = 0; i < ctx.symRecords.length; i = i + 1) {
			if (ctx.symRecords[i].kind == SymbolKind.EnumMember && !ctx.symRecords[i].isDecl) countEnum = countEnum + 1;
		}
	}
	assert countEnum == 4;
	// Line 3: \tK.A — tab(1) K(2) .(3) A(4)
	// MemberExpr at dot col=3, property A recorded at [4, 5)
	const sA = sgQueryAtPosition(ctx, 3, 4);
	assert sA != null;
	assert sA.name == "A";
	assert sA.kind == SymbolKind.EnumMember;
	// Line 4: \tK.B | K.C — tab(1) K(2) .(3) B(4) space(5) |(6) space(7) K(8) .(9) C(10)
	const sB = sgQueryAtPosition(ctx, 4, 4);
	assert sB != null;
	assert sB.name == "B";
	const sC = sgQueryAtPosition(ctx, 4, 10);
	assert sC != null;
	assert sC.name == "C";
	// Line 5: \tK.D — D at col 4
	const sD = sgQueryAtPosition(ctx, 5, 4);
	assert sD != null;
	assert sD.name == "D";
}

function checkedRecords(src: string): CheckerContext {
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) throw new Error("the test source does not parse");
	return checkProgram(pr.value);
}

function recordsAt(ctx: CheckerContext, line: int32, col: int32): int32 {
	let n = 0;
	for (const rec of sortedRecords(ctx)) {
		if (rec.line == line && rec.col == col) n = n + 1;
	}
	return n;
}

test "a generic body records the names, component tags and attributes it reads from outside it" {
	const ctx = checkedRecords("function View(): int32 { return 1; }\n"
		+ "function Card(props: { title: string }): int32 { return 1; }\n"
		+ "function helper(n: int32): int32 { return n; }\n"
		+ "function g<E>(e: E): int32 {\n"
		+ "\tconst k = helper(1);\n"
		+ "\tconst v = <View />;\n"
		+ "\tconst w = <Card title=\"one\" />;\n"
		+ "\treturn k;\n"
		+ "}\n"
		+ "class B {\n"
		+ "\tm<E>(e: E): int32 { return helper(2); }\n"
		+ "}\n");
	const read = sgQueryAtPosition(ctx, 5, 12);
	assert read != null && read.name == "helper" && read.kind == SymbolKind.Function;
	const tag = sgQueryAtPosition(ctx, 6, 13);
	assert tag != null && tag.name == "View" && tag.sym != null;
	const card = sgQueryAtPosition(ctx, 7, 13);
	assert card != null && card.name == "Card";
	const attr = sgQueryAtPosition(ctx, 7, 18);
	assert attr != null && attr.name == "title" && attr.kind == SymbolKind.Property;
	const methodRead = sgQueryAtPosition(ctx, 11, 29);
	assert methodRead != null && methodRead.name == "helper";
}

test "a local in a generic body that shadows a module name records no module symbol" {
	const ctx = checkedRecords("function helper(n: int32): int32 { return n; }\n"
		+ "function g<E>(e: E): int32 {\n"
		+ "\tconst helper = 3;\n"
		+ "\treturn helper;\n"
		+ "}\n");
	const shadowed = sgQueryAtPosition(ctx, 4, 9);
	assert shadowed == null || shadowed.kind != SymbolKind.Function;
}

test "an instance checked in its own module adds no second record at a generic body's site" {
	const ctx = checkedRecords("function helper(n: int32): int32 { return n; }\n"
		+ "function g<E>(e: E): int32 { return helper(1); }\n"
		+ "class C<T> {\n"
		+ "\tm(e: T): int32 { return helper(3); }\n"
		+ "}\n"
		+ "const r = g<int32>(1) + new C<int32>().m(1);\n");
	assert recordsAt(ctx, 2, 37) == 1;
	assert recordsAt(ctx, 4, 26) == 1;
}

test "import line: cursor in path triggers ImportPath" {
	// Test importContextFromAST directly with a hand-built ImportDecl node.
	// Simulates: import { BuildConfig } from "std/build";
	// BuildConfig at col 10, length 11 → lastNameEnd = 21
	// "std/build" starts at col ~29 (21 + 8 = 29)
	// col 30 should be past 21 + 8 = 29 → "path"
	const importNode = createNodeAt(NodeKind.ImportDecl, {
		importNames: ["BuildConfig"],
		importAliases: ["BuildConfig"],
		importSource: "std/build",
		importTypeNames: [],
		nameLocations: [makeLoc(1, 10)],
		aliasLocations: [makeLoc(1, 10)],
	}, makeLoc(1, 1));
	assert importContextFromAST(importNode, 30) == "path";
}

test "import line: cursor in braces triggers ImportName" {
	// Same ImportDecl — col 12 is inside the names region
	const importNode = createNodeAt(NodeKind.ImportDecl, {
		importNames: ["BuildConfig"],
		importAliases: ["BuildConfig"],
		importSource: "std/build",
		importTypeNames: [],
		nameLocations: [makeLoc(1, 10)],
		aliasLocations: [makeLoc(1, 10)],
	}, makeLoc(1, 1));
	assert importContextFromAST(importNode, 12) == "names";
}

test "empty line inside ObjectLiteral triggers ObjectField" {
	// Multi-line object with an empty line inside
	const src = "const x = {\n\n  a: 1,\n};";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	// Line 2 is the empty line — should detect ObjectField
	assert sgDetectCompletionContext(pr.value, 2, 1) == SgCompletionKind.ObjectField;
}

test "empty line inside NESTED ObjectLiteral triggers ObjectField" {
	// Simulates build.ms: const config = { root: "", fmt: {\n\n  useTabs: true,\n} };
	const src = "const config = {\n  root: \"\",\n  fmt: {\n\n    useTabs: true,\n  },\n};";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	// Line 4 is the empty line inside fmt:{} — should detect ObjectField
	const obj = findEnclosingObjectLiteral(pr.value, 4, 1);
	assert obj != null;
	assert sgDetectCompletionContext(pr.value, 4, 1) == SgCompletionKind.ObjectField;
}

test "call lookup finds a callee after many visited nodes" {
	let src = "";
	for (let i = 0; i < 300; i++) {
		src = src + "const v" + i.toString() + " = " + i.toString() + ";\n";
	}
	src = src + "area(1);";
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) { assert false; return; }
	const call = sgFindCallExprByCalleeLocation(pr.value, 301, 1);
	assert call != null;
}

function hintRows(src: string): string {
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) return "unparsed";
	const ctx = checkProgram(pr.value);
	const rows: string[] = [];
	for (const h of sgCollectInlayHints(ctx, pr.value, 1, 20)) rows.push(`${h.line}:${h.col} ${h.label}`);
	return rows.join(", ");
}

function symbolDetails(src: string): string {
	const pr = parseSource(src, createDefineTable());
	if (!pr.ok) return "unparsed";
	const ctx = checkProgram(pr.value);
	const rows: string[] = [];
	for (const s of sgCollectSymbolsInFile(ctx, pr.value)) rows.push(`${s.name}=${s.detail}`);
	return rows.join(", ");
}

test "a nested function's return hint and its calls' parameter hints come from its own symbol" {
	const rows = hintRows("function outer(): int32 {\n\tfunction inner(n: int32) { return n + 1; }\n\tconst r = inner(2);\n\treturn r;\n}\n");
	assert rows == "2:16 : (n: int32) => int32, 3:9 : int32, 3:18 n:", rows;
}

test "a call a macro built has no hints of its own, and the call the author passed into it keeps theirs" {
	const pr = parseSource("function add(a: int32, b: int32): int32 { return a + b; }\nconst r = add(add(1, 2), 3);\n", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const built = ((pr.value.data as ProgramData).programStmts[1].data as VariableDeclData).initializer!;
	built.flags = built.flags.incl(NodeFlag.FromTemplate);
	const rows: string[] = [];
	for (const h of sgCollectInlayHints(ctx, pr.value, 1, 20)) rows.push(`${h.line}:${h.col} ${h.label}`);
	assert rows.join(", ") == "2:8 : int32, 2:19 a:, 2:22 b:", rows.join(", ");
}

test "a declaration a macro built has no type hint" {
	const pr = parseSource("const r = 1;\n", createDefineTable());
	if (!pr.ok) { assert false; return; }
	const ctx = checkProgram(pr.value);
	const built = (pr.value.data as ProgramData).programStmts[0];
	built.flags = built.flags.incl(NodeFlag.FromTemplate);
	assert sgCollectInlayHints(ctx, pr.value, 1, 20).length == 0;
}

test "a call under try keeps its parameter hints" {
	const rows = hintRows("function d(top: int32, bottom: int32): Result<int32, string> { return Result.ok(top); }\nfunction run(): Result<int32, string> {\n\tconst v = try d(6, 3);\n\treturn Result.ok(v);\n}\n");
	assert rows.indexOf("3:18 top:, 3:21 bottom:") >= 0, rows;
}

test "a call inside a method call's arguments keeps its parameter hints" {
	const rows = hintRows("function sum(top: int32, bottom: int32): int32 { return top + bottom; }\nclass Box { keep(value: int32): int32 { return value; } }\nconst k = new Box().keep(sum(6, 3));\n");
	assert rows.indexOf("3:30 top:, 3:33 bottom:") >= 0, rows;
}

test "a converter call the checker inserted has no parameter hints" {
	const rows = hintRows("class Wrap { n: int32 = 7; }\nclass Holder { wrap: Wrap = new Wrap(); }\nconverter wrapCode(wrap: Wrap): int32 { return wrap.n; }\nfunction take(code: int32): int32 { return code; }\nconst holder = new Holder();\nconst r = take(holder.wrap);\n");
	assert rows == "6:8 : int32, 6:16 code:", rows;
}

test "a call to an overload takes the parameter hints of the overload it resolved to" {
	const rows = hintRows("function f(a: int32): int32 { return a; }\nfunction f(s: string): string { return s; }\nconst x = f(\"t\");\n");
	assert rows == "3:8 : string, 3:13 s:", rows;
}

test "each overload and each destructured name details the symbol declared at its name" {
	const details = symbolDetails("function f(a: int32): int32 { return a; }\nfunction f(s: string): string { return s; }\nconst [p, q] = [1, 2];\ntype Id = int32;\n");
	assert details == "f=(a: int32) => int32, f=(s: string) => string, p=int32, q=int32, Id=int32", details;
}
