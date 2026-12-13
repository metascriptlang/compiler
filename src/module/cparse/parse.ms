// cparse — Declaration parser
//
// Parses preprocessed tokens into top-level declarations (Obj[]).
// Skips function bodies (brace-matched), full expression parsing, and statements.

import { CToken, CTokenKind } from "./token";
import { Obj, ObjKind } from "./obj";
import { Diagnostic, DiagSeverity, makeDiag } from "./error";
import { TargetInfo } from "./target";
import { evalConstExpr } from "./eval";
import {
	CType, CTypeKind, CMember, makeVoid, makeBool, makeChar, makeSChar, makeUChar,
	makeShort, makeUShort, makeInt, makeUInt, makeLong, makeULong, makeLongLong,
	makeULongLong, makeFloat, makeDouble, makeLongDouble, makePointer, makeArray,
	makeFunc, makeEnum, makeStruct, makeUnion, makeMember, copyType,
	computeStructLayout, computeUnionLayout, isInteger,
} from "./type";

export interface ParseResult {
	objs: Obj[];
	diagnostics: Diagnostic[];
}

// ===== Parse Context =====

interface VarAttr {
	isTypedef: boolean;
	isStatic: boolean;
	isExtern: boolean;
	isInline: boolean;
}

interface ParseCtx {
	tok: CToken;
	target: TargetInfo;
	diags: Diagnostic[];
	objs: Obj[];
	// Scope: typedef names and struct/union/enum tags
	typedefs: HashMap<string, CType>;
	tags: HashMap<string, CType>;
	// Enum constant values for const expr evaluation (e.g., B = A | 2)
	enumConstants: HashMap<string, int64>;
	layoutAttrSeen: boolean;
	pack: int32;
	packStack: int32[];
	packUnknown: boolean;
}

// ===== Token Consumption Helpers =====

function eq(ctx: ParseCtx, s: string): boolean {
	if (ctx.tok == null) return false;
	return ctx.tok.stringVal == s;
}

function advance(ctx: ParseCtx): void {
	if (ctx.tok == null) return;
	if (ctx.tok.kind != CTokenKind.Eof) {
		const next = ctx.tok.next;
		if (next == null) return; // guard: dangling end
		ctx.tok = next;
	}
}

function expect(ctx: ParseCtx, s: string): void {
	if (ctx.tok == null) return;
	if (ctx.tok.stringVal != s) {
		ctx.diags.push(makeDiag(DiagSeverity.Error, ctx.tok.file, ctx.tok.line, ctx.tok.col,
			`expected '${s}', got '${ctx.tok.stringVal}'`));
		return;
	}
	advance(ctx);
}

function skipStuck(ctx: ParseCtx): void {
	ctx.diags.push(makeDiag(DiagSeverity.Error, ctx.tok.file, ctx.tok.line, ctx.tok.col,
		`cannot parse at '${ctx.tok.stringVal}'`));
	while (!isEnd(ctx) && !eq(ctx, ";")) advance(ctx);
	if (eq(ctx, ";")) advance(ctx);
}

function consume(ctx: ParseCtx, s: string): boolean {
	if (ctx.tok == null) return false;
	if (ctx.tok.stringVal == s) {
		advance(ctx);
		return true;
	}
	return false;
}

function isEnd(ctx: ParseCtx): boolean {
	if (ctx.tok == null) return true;
	return ctx.tok.kind == CTokenKind.Eof;
}

// ===== Is Typename =====

function isTypename(ctx: ParseCtx): boolean {
	if (ctx.tok == null) return false;
	const s = ctx.tok.stringVal;
	if (ctx.tok.kind != CTokenKind.Keyword && ctx.tok.kind != CTokenKind.Ident) return false;
	return s == "void" || s == "char" || s == "short" || s == "int" || s == "long" ||
		s == "float" || s == "double" || s == "signed" || s == "unsigned" ||
		s == "_Bool" || s == "struct" || s == "union" || s == "enum" ||
		s == "typedef" || s == "static" || s == "extern" || s == "inline" ||
		s == "const" || s == "volatile" || s == "auto" || s == "register" ||
		s == "restrict" || s == "__restrict" || s == "__restrict__" || s == "_Noreturn" ||
		s == "_Atomic" || s == "_Alignas" || s == "_Thread_local" || s == "__thread" ||
		s == "__attribute__" ||
		ctx.typedefs.has(s);
}

function newVarAttr(): VarAttr {
	return { isTypedef: false, isStatic: false, isExtern: false, isInline: false };
}

// ===== declspec: Declaration Specifiers =====
// Builds the base type from keywords + struct/union/enum/typedef.

const SPEC_VOID = 1;
const SPEC_BOOL = 4;
const SPEC_CHAR = 16;
const SPEC_SHORT = 64;
const SPEC_INT = 256;
const SPEC_LONG = 1024;
const SPEC_FLOAT = 4096;
const SPEC_DOUBLE = 16384;
const SPEC_OTHER = 65536;
const SPEC_SIGNED = 131072;
const SPEC_UNSIGNED = 262144;

function declspec(ctx: ParseCtx, attr: VarAttr): CType {
	let ty = makeInt(ctx.target);
	let counter = 0;
	let isConst = false;

	while (isTypename(ctx)) {
		const beforeIter = ctx.tok;
		const s = ctx.tok.stringVal;

		// Storage class specifiers
		if (s == "typedef" || s == "static" || s == "extern" || s == "inline" ||
			s == "_Thread_local" || s == "__thread") {
			if (s == "typedef") attr.isTypedef = true;
			else if (s == "static") attr.isStatic = true;
			else if (s == "extern") attr.isExtern = true;
			else if (s == "inline") attr.isInline = true;
			advance(ctx);
			continue;
		}

		// Qualifiers — const is recorded (→ Borrow<T> at cimport), others ignored
		if (s == "const" || s == "volatile" || s == "auto" || s == "register" ||
			s == "restrict" || s == "__restrict" || s == "__restrict__" || s == "_Noreturn") {
			if (s == "const") isConst = true;
			advance(ctx);
			continue;
		}

		// _Atomic
		if (s == "_Atomic") {
			advance(ctx);
			if (eq(ctx, "(")) {
				advance(ctx);
				const beforeTypename = ctx.tok;
				ty = typename(ctx);
				// If typename didn't advance (unknown type), skip to closing )
				if (ctx.tok == beforeTypename) {
					while (!isEnd(ctx) && !eq(ctx, ")")) advance(ctx);
				}
				expect(ctx, ")");
			}
			continue;
		}

		if (s == "_Alignas") {
			ctx.layoutAttrSeen = true;
			advance(ctx);
			expect(ctx, "(");
			skipParens(ctx, 1);
			continue;
		}

		if (s == "__attribute__") {
			skipAttribute(ctx);
			continue;
		}

		// User-defined types: struct, union, enum, typedef name
		if (s == "struct" || s == "union" || s == "enum" || ctx.typedefs.has(s)) {
			if (counter != 0) break;

			match (s) {
				"struct" => { advance(ctx); ty = structDecl(ctx); },
				"union" => { advance(ctx); ty = unionDecl(ctx); },
				"enum" => { advance(ctx); ty = enumSpecifier(ctx); },
				_ => { const td = ctx.typedefs.get(s); if (td != null) ty = spelledAs(td, s); advance(ctx); },
			};
			counter = counter + SPEC_OTHER;
			continue;
		}

		// Built-in type keywords
		if (s == "void") counter = counter + SPEC_VOID;
		else if (s == "_Bool") counter = counter + SPEC_BOOL;
		else if (s == "char") counter = counter + SPEC_CHAR;
		else if (s == "short") counter = counter + SPEC_SHORT;
		else if (s == "int") counter = counter + SPEC_INT;
		else if (s == "long") counter = counter + SPEC_LONG;
		else if (s == "float") counter = counter + SPEC_FLOAT;
		else if (s == "double") counter = counter + SPEC_DOUBLE;
		else if (s == "signed") counter = counter | SPEC_SIGNED;
		else if (s == "unsigned") counter = counter | SPEC_UNSIGNED;
		else break;

		// Map counter to type
		if (counter == SPEC_VOID) ty = makeVoid();
		else if (counter == SPEC_BOOL) ty = makeBool();
		else if (counter == SPEC_CHAR) ty = makeChar(ctx.target);
		else if (counter == SPEC_SIGNED + SPEC_CHAR) ty = makeSChar();
		else if (counter == SPEC_UNSIGNED + SPEC_CHAR) ty = makeUChar();
		else if (counter == SPEC_SHORT || counter == SPEC_SHORT + SPEC_INT ||
				 counter == SPEC_SIGNED + SPEC_SHORT || counter == SPEC_SIGNED + SPEC_SHORT + SPEC_INT) ty = makeShort(ctx.target);
		else if (counter == SPEC_UNSIGNED + SPEC_SHORT || counter == SPEC_UNSIGNED + SPEC_SHORT + SPEC_INT) ty = makeUShort(ctx.target);
		else if (counter == SPEC_INT || counter == SPEC_SIGNED || counter == SPEC_SIGNED + SPEC_INT) ty = makeInt(ctx.target);
		else if (counter == SPEC_UNSIGNED || counter == SPEC_UNSIGNED + SPEC_INT) ty = makeUInt(ctx.target);
		else if (counter == SPEC_LONG || counter == SPEC_LONG + SPEC_INT ||
				 counter == SPEC_SIGNED + SPEC_LONG || counter == SPEC_SIGNED + SPEC_LONG + SPEC_INT) ty = makeLong(ctx.target);
		else if (counter == SPEC_UNSIGNED + SPEC_LONG || counter == SPEC_UNSIGNED + SPEC_LONG + SPEC_INT) ty = makeULong(ctx.target);
		else if (counter == SPEC_LONG + SPEC_LONG || counter == SPEC_LONG + SPEC_LONG + SPEC_INT ||
				 counter == SPEC_SIGNED + SPEC_LONG + SPEC_LONG || counter == SPEC_SIGNED + SPEC_LONG + SPEC_LONG + SPEC_INT) ty = makeLongLong(ctx.target);
		else if (counter == SPEC_UNSIGNED + SPEC_LONG + SPEC_LONG || counter == SPEC_UNSIGNED + SPEC_LONG + SPEC_LONG + SPEC_INT) ty = makeULongLong(ctx.target);
		else if (counter == SPEC_FLOAT) ty = makeFloat(ctx.target);
		else if (counter == SPEC_DOUBLE) ty = makeDouble(ctx.target);
		else if (counter == SPEC_LONG + SPEC_DOUBLE) ty = makeLongDouble(ctx.target);
		else {
			ctx.diags.push(makeDiag(DiagSeverity.Error, ctx.tok.file, ctx.tok.line, ctx.tok.col,
				"invalid type specifier combination"));
		}

		advance(ctx);

		// Safety: if no progress this iteration, break to prevent infinite loop
		if (ctx.tok == beforeIter) break;
	}

	// Heuristic: unknown identifier followed by identifier, *, or ( in declaration context.
	// Two consecutive identifiers always means "type name" in C — no other valid interpretation.
	// Treat the first as an opaque type. Only triggers when #include didn't provide the typedef.
	// When headers ARE available, typedefs resolve normally and this never runs.
	if (counter == 0 && ctx.tok != null && ctx.tok.kind == CTokenKind.Ident &&
		ctx.tok.next != null &&
		(ctx.tok.next.kind == CTokenKind.Ident || ctx.tok.next.stringVal == "*" || ctx.tok.next.stringVal == "(")) {
		const opaqueName = ctx.tok.stringVal;
		const opaqueType = makeStruct();
		opaqueType.tagName = opaqueName;
		opaqueType.typedefName = opaqueName;
		opaqueType.isComplete = false; // mark as opaque — emitter maps to unknown
		ty = opaqueType;
		advance(ctx);
		// Do NOT register in typedefs — heuristic guesses can conflict with
		// later real typedefs (e.g., size_t from stddef.h).
	}

	// const on the base type (e.g. `const float`) — copy before marking so a shared
	// typedef CType isn't polluted. cimport maps a const pointee to Borrow<T>.
	if (isConst) { ty = copyType(ty); ty.isConst = true; }
	return ty;
}

// ===== Balanced-paren skipping =====

// Cursor ends just past the closing `)` that balances `startDepth` opens.
function skipParens(ctx: ParseCtx, startDepth: int32): void {
	let depth = startDepth;
	while (!isEnd(ctx) && depth > 0) {
		if (eq(ctx, "(")) depth = depth + 1;
		if (eq(ctx, ")")) depth = depth - 1;
		advance(ctx);
	}
}

// ===== Skip __attribute__((...)) =====

const LAYOUT_ATTRIBUTES: readonly string[] = [
	"packed", "aligned", "mode", "vector_size", "ext_vector_type", "ms_struct", "gcc_struct", "transparent_union",
];

function isLayoutAttribute(name: string): boolean {
	const bare = name.startsWith("__") && name.endsWith("__") && name.length > 4 ? name.slice(2, name.length - 2) : name;
	for (const a of LAYOUT_ATTRIBUTES) {
		if (a == bare) return true;
	}
	return false;
}

function skipAttribute(ctx: ParseCtx): void {
	advance(ctx); // skip __attribute__
	if (!eq(ctx, "(")) return;
	advance(ctx); // skip (
	if (!eq(ctx, "(")) return;
	advance(ctx); // skip (
	let depth = 2;
	while (!isEnd(ctx) && depth > 0) {
		if (eq(ctx, "(")) depth = depth + 1;
		if (eq(ctx, ")")) depth = depth - 1;
		if (ctx.tok.kind == CTokenKind.Ident && isLayoutAttribute(ctx.tok.stringVal)) ctx.layoutAttrSeen = true;
		advance(ctx);
	}
}

function skipAttributes(ctx: ParseCtx): void {
	while (eq(ctx, "__attribute__")) skipAttribute(ctx);
}

// `#pragma pack` reaches the parser as a `#pragma` token followed by the
// directive's own tokens (see preprocess.ms). Forms other than (), (N), (push),
// (push, N), (pop) and (show) leave the packing unknown for the rest of the unit.
function pragmaPack(ctx: ParseCtx): void {
	advance(ctx);
	advance(ctx);
	if (!consume(ctx, "(")) { ctx.packUnknown = true; return; }
	const args: CToken[] = [];
	while (!isEnd(ctx) && !eq(ctx, ")")) {
		if (!eq(ctx, ",")) args.push(ctx.tok);
		advance(ctx);
	}
	consume(ctx, ")");
	if (args.length == 0) { ctx.pack = 0; return; }
	const head = args[0];
	if (args.length == 1 && head.kind == CTokenKind.Num) { ctx.pack = head.intVal as int32; return; }
	if (head.stringVal == "show" && args.length == 1) return;
	if (head.stringVal == "push" && args.length == 1) { ctx.packStack.push(ctx.pack); return; }
	if (head.stringVal == "push" && args.length == 2 && args[1].kind == CTokenKind.Num) {
		ctx.packStack.push(ctx.pack);
		ctx.pack = args[1].intVal as int32;
		return;
	}
	if (head.stringVal == "pop" && args.length == 1 && ctx.packStack.length > 0) { ctx.pack = ctx.packStack.pop(); return; }
	ctx.packUnknown = true;
}

// `_Pragma("...")`: a pack pragma in operator form leaves the packing unknown.
function skipPragmaOperator(ctx: ParseCtx): void {
	advance(ctx);
	if (!consume(ctx, "(")) return;
	if (ctx.tok.kind == CTokenKind.Str && ctx.tok.stringVal.trim().startsWith("pack")) ctx.packUnknown = true;
	skipParens(ctx, 1);
}

function skipPragmas(ctx: ParseCtx): boolean {
	if (eq(ctx, "#pragma")) { pragmaPack(ctx); return true; }
	if (eq(ctx, "_Pragma")) { skipPragmaOperator(ctx); return true; }
	return false;
}

function layoutKnownType(t: CType): boolean {
	if (t.kind == CTypeKind.Array && t.base != null) return layoutKnownType(t.base);
	return t.layoutKnown;
}

function membersLayoutKnown(members: CMember[]): boolean {
	for (const m of members) {
		if (m.name == "" || m.bitWidth != null || !layoutKnownType(m.type)) return false;
	}
	return true;
}

// ===== Pointers =====

function pointers(ctx: ParseCtx, ty: CType): CType {
	while (consume(ctx, "*")) {
		ty = makePointer(ctx.target, ty);
		while (eq(ctx, "const") || eq(ctx, "volatile") || eq(ctx, "restrict") ||
			   eq(ctx, "__restrict") || eq(ctx, "__restrict__")) {
			advance(ctx);
		}
	}
	return ty;
}

// ===== Type Suffix (array / function) =====

function typeSuffix(ctx: ParseCtx, ty: CType): CType {
	if (eq(ctx, "(")) {
		advance(ctx);
		return funcParams(ctx, ty);
	}
	if (eq(ctx, "[")) {
		advance(ctx);
		return arrayDimensions(ctx, ty);
	}
	return ty;
}

function funcParams(ctx: ParseCtx, returnTy: CType): CType {
	// void parameter list
	if (eq(ctx, "void") && ctx.tok.next != null && ctx.tok.next.stringVal == ")") {
		advance(ctx); // skip void
		advance(ctx); // skip )
		return makeFunc(returnTy);
	}

	const params: CType[] = [];
	const paramNames: string[] = [];
	let isVariadic = false;

	while (!eq(ctx, ")") && !isEnd(ctx)) {
		const paramStart = ctx.tok;
		if (params.length > 0) expect(ctx, ",");

		if (eq(ctx, "...")) {
			isVariadic = true;
			advance(ctx);
			break;
		}

		const dummyAttr = newVarAttr();
		let paramTy = declspec(ctx, dummyAttr);
		const declResult = declarator(ctx, paramTy);
		paramTy = declResult.type;
		const paramName = declResult.name;

		// Array decay to pointer (C rule)
		if (paramTy.kind == CTypeKind.Array) {
			paramTy = makePointer(ctx.target, paramTy.base);
		}
		// Function decay to pointer
		if (paramTy.kind == CTypeKind.Func) {
			paramTy = makePointer(ctx.target, paramTy);
		}

		params.push(paramTy);
		paramNames.push(paramName);

		// Error recovery: break if no progress
		if (ctx.tok == paramStart) {
			while (!isEnd(ctx) && !eq(ctx, ")") && !eq(ctx, ";")) advance(ctx);
			break;
		}
	}

	if (params.length == 0) isVariadic = true; // f() means variadic in C
	expect(ctx, ")");

	const fn = makeFunc(returnTy);
	fn.params = params;
	fn.paramNames = paramNames;
	fn.isVariadic = isVariadic;
	return fn;
}

function arrayDimensions(ctx: ParseCtx, ty: CType): CType {
	// Skip static/restrict qualifiers
	while (eq(ctx, "static") || eq(ctx, "restrict")) advance(ctx);

	if (eq(ctx, "]")) {
		advance(ctx);
		ty = typeSuffix(ctx, ty);
		return makeArray(ty, -1); // incomplete array
	}

	// Parse constant expression for array size
	let size = 0;
	if (!eq(ctx, "]")) {
		const sizeAt = ctx.tok;
		const evalResult = evalConstExpr(ctx.tok, ctx.enumConstants);
		ctx.tok = evalResult.tok;
		if (evalResult.ok) {
			size = evalResult.value as int32;
		} else {
			ctx.diags.push(makeDiag(DiagSeverity.Error, sizeAt.file, sizeAt.line, sizeAt.col,
				`array size: ${evalResult.error}`));
		}
	}
	expect(ctx, "]");
	ty = typeSuffix(ctx, ty);
	return makeArray(ty, size);
}

// A struct, union or enum is one type however it is named, so it is spelled by the typedef
// that first names it; any other type a typedef names is spelled at each use by the name written
// there, without renaming the declarations that wrote the type before.
function spelledAs(td: CType, name: string): CType {
	if (isTagType(td)) return td;
	const t = copyType(td);
	t.typedefName = name;
	return t;
}

function isTagType(t: CType): boolean {
	return t.kind == CTypeKind.Struct || t.kind == CTypeKind.Union || t.kind == CTypeKind.Enum;
}

// ===== Declarator =====

interface DeclResult {
	type: CType;
	name: string;
	at: CToken;
}

// The token a declaration's text was written at: a token a macro produced is written where the
// macro was invoked, not where it was defined.
function writtenAt(tok: CToken): CToken {
	let at = tok;
	while (at.origin != null) at = at.origin;
	return at;
}

function declarator(ctx: ParseCtx, ty: CType): DeclResult {
	ty = pointers(ctx, ty);

	// Grouped declarator: (declarator)
	if (eq(ctx, "(") && !isTypename(ctx) && ctx.tok.next != null && ctx.tok.next.stringVal != ")") {
		// Lookahead: is this a grouped declarator or a function parameter list?
		// If next token after ( is * or an identifier followed by ) or [ or (, it's grouped.
		const next = ctx.tok.next;
		if (next != null && (next.stringVal == "*" || (next.kind == CTokenKind.Ident && !isTypenameStr(ctx, next.stringVal)))) {
			const saved = ctx.tok;
			advance(ctx); // skip (
			// First pass: skip the declarator to find )
			skipDeclarator(ctx);
			expect(ctx, ")");
			// Apply suffix (array/function) to the OUTER type
			ty = typeSuffix(ctx, ty);
			// Save position after first pass (past all suffixes)
			const afterSuffix = ctx.tok;
			// Second pass: re-parse the inner declarator with the resolved type
			ctx.tok = saved.next;
			const inner = declarator(ctx, ty);
			// Restore position to after the suffix (skip tokens consumed in first pass)
			ctx.tok = afterSuffix;
			return inner;
		}
	}

	// Identifier
	let name = "";
	let at = writtenAt(ctx.tok);
	if (ctx.tok.kind == CTokenKind.Ident) {
		name = ctx.tok.stringVal;
		advance(ctx);
	}

	ty = typeSuffix(ctx, ty);
	return { type: ty, name, at };
}

const TYPE_KEYWORDS: readonly string[] = [
	"void", "char", "short", "int", "long", "float", "double",
	"signed", "unsigned", "_Bool", "struct", "union", "enum",
];

function isTypenameStr(ctx: ParseCtx, s: string): boolean {
	for (const kw of TYPE_KEYWORDS) {
		if (s == kw) return true;
	}
	return ctx.typedefs.has(s);
}

// Skip a declarator without building a type (for the spiral rule first pass).
function skipDeclarator(ctx: ParseCtx): void {
	while (consume(ctx, "*")) {
		while (eq(ctx, "const") || eq(ctx, "volatile") || eq(ctx, "restrict") ||
			   eq(ctx, "__restrict") || eq(ctx, "__restrict__")) advance(ctx);
	}
	if (eq(ctx, "(")) {
		advance(ctx);
		skipDeclarator(ctx);
		expect(ctx, ")");
	} else if (ctx.tok.kind == CTokenKind.Ident) {
		advance(ctx);
	}
	if (eq(ctx, "(")) {
		advance(ctx);
		skipParens(ctx, 1);
	} else if (eq(ctx, "[")) {
		advance(ctx);
		while (!isEnd(ctx) && !eq(ctx, "]")) advance(ctx);
		if (eq(ctx, "]")) advance(ctx);
	}
}

// typename = declspec abstract-declarator
function typename(ctx: ParseCtx): CType {
	const dummyAttr = newVarAttr();
	let ty = declspec(ctx, dummyAttr);
	ty = pointers(ctx, ty);
	ty = typeSuffix(ctx, ty);
	return ty;
}

// ===== Struct / Union =====

function structOrUnionDecl(ctx: ParseCtx, isUnion: boolean): CType {
	const outerAttrSeen = ctx.layoutAttrSeen;
	ctx.layoutAttrSeen = false;
	const ty = structOrUnionBody(ctx, isUnion);
	ctx.layoutAttrSeen = outerAttrSeen || ctx.layoutAttrSeen;
	return ty;
}

function structOrUnionBody(ctx: ParseCtx, isUnion: boolean): CType {
	skipAttributes(ctx);

	// Optional tag name
	let tagName = "";
	if (ctx.tok != null && ctx.tok.kind == CTokenKind.Ident) {
		tagName = ctx.tok.stringVal;
		advance(ctx);
	}

	// No body: forward declaration or reference
	if (!eq(ctx, "{")) {
		if (tagName != "") {
			const existingTag = ctx.tags.get(tagName);
			if (existingTag != null) return existingTag;
		}
		const ty = isUnion ? makeUnion() : makeStruct();
		ty.tagName = tagName;
		if (tagName != "") ctx.tags.set(tagName, ty);
		return ty;
	}

	// Parse body
	const existingTag = tagName != "" ? ctx.tags.get(tagName) : null;
	const ty = existingTag != null ? existingTag : (isUnion ? makeUnion() : makeStruct());
	ty.tagName = tagName;
	if (tagName != "") ctx.tags.set(tagName, ty);

	const packed = ctx.pack != 0 || ctx.packUnknown;
	advance(ctx); // skip {
	ty.members = structMembers(ctx);
	expect(ctx, "}");

	skipAttributes(ctx);

	if (isUnion) computeUnionLayout(ty);
	else computeStructLayout(ty);
	ty.layoutKnown = !packed && !ctx.layoutAttrSeen && membersLayoutKnown(ty.members);
	return ty;
}

function structDecl(ctx: ParseCtx): CType {
	return structOrUnionDecl(ctx, false);
}

function unionDecl(ctx: ParseCtx): CType {
	return structOrUnionDecl(ctx, true);
}

function structMembers(ctx: ParseCtx): CMember[] {
	const members: CMember[] = [];

	while (!eq(ctx, "}") && !isEnd(ctx)) {
		if (skipPragmas(ctx)) continue;
		skipAttributes(ctx);

		const beforeDecl = ctx.tok;
		const dummyAttr = newVarAttr();
		const baseTy = declspec(ctx, dummyAttr);

		// If declspec didn't advance (unknown type like int32_t without typedef),
		// skip to next semicolon to avoid infinite loop
		if (ctx.tok == beforeDecl) {
			while (!isEnd(ctx) && !eq(ctx, ";") && !eq(ctx, "}")) advance(ctx);
			if (eq(ctx, ";")) advance(ctx);
			continue;
		}

		if (eq(ctx, ";") && (baseTy.kind == CTypeKind.Struct || baseTy.kind == CTypeKind.Union)) {
			members.push(makeMember("", baseTy));
			advance(ctx);
			continue;
		}

		// Handle multiple declarators: int a, b, c;
		let first = true;
		while (!eq(ctx, ";") && !isEnd(ctx)) {
			const memberStart = ctx.tok;
			if (!first) expect(ctx, ",");
			first = false;

			const declResult = declarator(ctx, baseTy);
			let memTy = declResult.type;
			const memName = declResult.name;
			skipAttributes(ctx);

			// Bitfield: int x : 3;
			let bitWidth: int32 | null = null;
			if (consume(ctx, ":")) {
				const widthAt = ctx.tok;
				const evalResult = evalConstExpr(ctx.tok, ctx.enumConstants);
				ctx.tok = evalResult.tok;
				if (evalResult.ok) {
					bitWidth = evalResult.value as int32;
				} else {
					ctx.diags.push(makeDiag(DiagSeverity.Error, widthAt.file, widthAt.line, widthAt.col,
						`bit-field width: ${evalResult.error}`));
				}
				skipAttributes(ctx);
			}

			const mem = makeMember(memName, memTy);
			mem.bitWidth = bitWidth;
			if (bitWidth != null) mem.bitOffset = 0;
			members.push(mem);

			// Error recovery: break if no progress
			if (ctx.tok == memberStart) {
				while (!isEnd(ctx) && !eq(ctx, ";") && !eq(ctx, "}")) advance(ctx);
				break;
			}
		}
		expect(ctx, ";");
	}

	return members;
}

// ===== Enum =====

function fitUnderlying(enumTy: CType, under: CType): void {
	enumTy.size = under.size;
	enumTy.align = under.align;
	enumTy.isSigned = under.isSigned;
}

function enumSpecifier(ctx: ParseCtx): CType {
	while (eq(ctx, "__attribute__")) skipAttribute(ctx);

	let tagName = "";
	if (ctx.tok != null && ctx.tok.kind == CTokenKind.Ident) {
		tagName = ctx.tok.stringVal;
		advance(ctx);
	}

	// C23 fixed underlying type: enum [tag] : type-specifier. A `:` before a non-type is a bit-field width.
	let fixed: CType | null = null;
	if (eq(ctx, ":") && ctx.tok.next != null && isTypenameStr(ctx, ctx.tok.next.stringVal)) {
		advance(ctx);
		const at = ctx.tok;
		const under = declspec(ctx, newVarAttr());
		if (isInteger(under) && under.kind != CTypeKind.Enum) {
			fixed = under;
		} else {
			ctx.diags.push(makeDiag(DiagSeverity.Error, at.file, at.line, at.col,
				"enum underlying type must be an integer type"));
		}
	}

	if (!eq(ctx, "{")) {
		if (tagName != "") {
			const existingTag = ctx.tags.get(tagName);
			if (existingTag != null) return existingTag;
		}
		const ty = makeEnum(ctx.target);
		ty.tagName = tagName;
		if (fixed != null) fitUnderlying(ty, fixed);
		if (tagName != "") ctx.tags.set(tagName, ty);
		return ty;
	}

	const ty = makeEnum(ctx.target);
	ty.tagName = tagName;
	if (fixed != null) fitUnderlying(ty, fixed);
	if (tagName != "") ctx.tags.set(tagName, ty);

	advance(ctx); // skip {
	let enumVal: int64 = 0 as int64;

	while (!eq(ctx, "}") && !isEnd(ctx)) {
		const name = ctx.tok.stringVal;
		const nameAt = writtenAt(ctx.tok);
		advance(ctx);

		if (consume(ctx, "=")) {
			const evalResult = evalConstExpr(ctx.tok, ctx.enumConstants);
			ctx.tok = evalResult.tok;
			if (evalResult.ok) {
				enumVal = evalResult.value;
			} else {
				ctx.diags.push(makeDiag(DiagSeverity.Error, nameAt.file, nameAt.line, nameAt.col,
					`enum value: ${evalResult.error}`));
			}
		}

		// Register enum constant as an Obj and in the constants map
		ctx.objs.push({
			kind: ObjKind.EnumConstant,
			name,
			type: ty,
			isStatic: false,
			isExtern: false,
			isDefinition: true,
			enumValue: enumVal,
			file: nameAt.file,
			line: nameAt.line,
		});
		ctx.enumConstants.set(name, enumVal);

		enumVal = (enumVal + (1 as int64)) as int64;
		if (!eq(ctx, "}")) expect(ctx, ",");
	}
	expect(ctx, "}");

	return ty;
}

// ===== Skip Function Body =====

function skipFunctionBody(ctx: ParseCtx): void {
	expect(ctx, "{");
	let depth = 1;
	while (!isEnd(ctx) && depth > 0) {
		if (eq(ctx, "{")) depth = depth + 1;
		if (eq(ctx, "}")) depth = depth - 1;
		if (depth > 0) advance(ctx);
	}
	if (eq(ctx, "}")) advance(ctx);
}

// ===== Top-Level Parse Loop =====

export function parseTranslationUnit(head: CToken, target: TargetInfo): ParseResult {
	const ctx: ParseCtx = {
		tok: head,
		target,
		diags: [],
		objs: [],
		typedefs: new HashMap<string, CType>(),
		tags: new HashMap<string, CType>(),
		enumConstants: new HashMap<string, int64>(),
		layoutAttrSeen: false,
		pack: 0,
		packStack: [],
		packUnknown: false,
	};

	let lastStart: CToken | null = null;
	while (!isEnd(ctx)) {
		if (ctx.tok == lastStart) {
			skipStuck(ctx);
			continue;
		}
		lastStart = ctx.tok;
		// Skip stray semicolons and braces
		if (consume(ctx, ";")) continue;
		if (consume(ctx, "}")) continue;
		if (skipPragmas(ctx)) continue;
		// Top-level { is always a function body (struct/union/enum bodies are
		// consumed by declspec). Skip via brace matching.
		if (eq(ctx, "{")) {
			skipFunctionBody(ctx);
			continue;
		}
		// C11 _Static_assert(expr, "msg"); — value-level only, no declaration.
		if (eq(ctx, "_Static_assert") || eq(ctx, "static_assert")) {
			advance(ctx);
			if (eq(ctx, "(")) {
				advance(ctx);
				skipParens(ctx, 1);
			}
			if (eq(ctx, ";")) advance(ctx);
			continue;
		}
		// Statement keywords (return, if, while, for, switch, do, goto, break,
		// continue, case, default) mean we're inside a function body that wasn't
		// caught by skipFunctionBody. Skip to next } at depth 0.
		if (ctx.tok != null && ctx.tok.kind == CTokenKind.Keyword) {
			const kw = ctx.tok.stringVal;
			if (kw == "return" || kw == "if" || kw == "while" || kw == "for" ||
				kw == "switch" || kw == "do" || kw == "goto" || kw == "break" ||
				kw == "continue" || kw == "case" || kw == "default") {
				// Skip to next ; while brace-matching any { } blocks
				while (!isEnd(ctx) && !eq(ctx, ";")) {
					if (eq(ctx, "{")) { skipFunctionBody(ctx); }
					else { advance(ctx); }
				}
				if (eq(ctx, ";")) advance(ctx);
				continue;
			}
		}

		// Track position — if no progress after a full iteration, skip to next ;
		const iterStart = ctx.tok;

		const attr = newVarAttr();
		ctx.layoutAttrSeen = false;
		const baseTy = declspec(ctx, attr);

		// typedef
		if (attr.isTypedef) {
			parseTypedef(ctx, baseTy);
			continue;
		}
		if (consume(ctx, ";")) continue;

		const declResult = declarator(ctx, baseTy);
		const ty = declResult.type;
		const name = declResult.name;

		// After declarator, if we see { it's always a function body — skip it
		// regardless of whether the type resolved as Func (might misparse)
		if (eq(ctx, "{")) {
			skipFunctionBody(ctx);
			if (name != "") {
				ctx.objs.push({
					kind: ObjKind.Function,
					name,
					type: ty.kind == CTypeKind.Func ? ty : makeFunc(ty),
					isStatic: attr.isStatic,
					isExtern: attr.isExtern,
					isDefinition: true,
					enumValue: 0 as int64,
					file: declResult.at.file,
					line: declResult.at.line,
				});
			}
			continue;
		}

		// Function declaration (no body)
		if (ty.kind == CTypeKind.Func) {
			if (eq(ctx, "{")) {
				skipFunctionBody(ctx);
			} else {
				expect(ctx, ";");
			}
			ctx.objs.push({
				kind: ObjKind.Function,
				name,
				type: ty,
				isStatic: attr.isStatic,
				isExtern: attr.isExtern,
				isDefinition: false,
				enumValue: 0 as int64,
				file: declResult.at.file,
				line: declResult.at.line,
			});
			continue;
		}

		// Variable declaration(s)
		ctx.objs.push({
			kind: ObjKind.Variable,
			name,
			type: ty,
			isStatic: attr.isStatic,
			isExtern: attr.isExtern,
			isDefinition: !attr.isExtern,
			enumValue: 0 as int64,
			file: declResult.at.file,
			line: declResult.at.line,
		});

		// Handle multiple declarators: int a, b;
		while (consume(ctx, ",")) {
			const declResult2 = declarator(ctx, baseTy);
			const ty2 = declResult2.type;
			const name2 = declResult2.name;
			ctx.objs.push({
				kind: ObjKind.Variable,
				name: name2,
				type: ty2,
				isStatic: attr.isStatic,
				isExtern: attr.isExtern,
				isDefinition: !attr.isExtern,
				enumValue: 0 as int64,
				file: declResult2.at.file,
				line: declResult2.at.line,
			});
		}

		// Skip initializer: = expr. Brace-match aggregate initializers
		// ({1, 2} / { .a = 1 }) so their internal commas don't end the scan.
		if (consume(ctx, "=")) {
			while (!isEnd(ctx) && !eq(ctx, ";") && !eq(ctx, ",")) {
				if (eq(ctx, "{")) skipFunctionBody(ctx);
				else advance(ctx);
			}
		}

		// If we hit { instead of ;, it's a function body we didn't recognize — skip it
		if (eq(ctx, "{")) {
			skipFunctionBody(ctx);
			continue;
		}

		expect(ctx, ";");

		// Error recovery: if no progress this iteration, skip to next ; or }
		// Also brace-match any { blocks encountered (function bodies, compound literals)
		if (ctx.tok == iterStart) {
			while (!isEnd(ctx) && !eq(ctx, ";")) {
				if (eq(ctx, "{")) {
					skipFunctionBody(ctx);
				} else if (eq(ctx, "}")) {
					advance(ctx);
					break;
				} else {
					advance(ctx);
				}
			}
			if (eq(ctx, ";")) advance(ctx);
		}
	}

	return { objs: ctx.objs, diagnostics: ctx.diags };
}

// ===== Typedef =====

function parseTypedef(ctx: ParseCtx, baseTy: CType): void {
	const specAttrSeen = ctx.layoutAttrSeen;
	let first = true;
	while (!eq(ctx, ";") && !isEnd(ctx)) {
		const declStart = ctx.tok;
		if (!first) expect(ctx, ",");
		first = false;

		const declResult = declarator(ctx, baseTy);
		const name = declResult.name;
		ctx.layoutAttrSeen = false;
		skipAttributes(ctx);
		let ty = declResult.type;
		if ((specAttrSeen || ctx.layoutAttrSeen) && ty.layoutKnown) {
			ty = copyType(ty);
			ty.layoutKnown = false;
		}

		if (name != "") {
			if (isTagType(ty) && ty.typedefName == "") ty.typedefName = name;
			ctx.typedefs.set(name, ty);
			ctx.objs.push({
				kind: ObjKind.TypedefName,
				name,
				type: ty,
				isStatic: false,
				isExtern: false,
				isDefinition: true,
				enumValue: 0 as int64,
				file: declResult.at.file,
				line: declResult.at.line,
			});
		}
		if (ctx.tok == declStart) {
			skipStuck(ctx);
			return;
		}
	}
	expect(ctx, ";");
}

// ===== Tests =====

// Parser tests live in the emitter's test suite (src/module/cimport/emit.ms)
// and in `msc test src/module/cparse/parse.ms`.
