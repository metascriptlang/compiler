// LSP Query Handlers — Hover, Document Symbol, Signature Help, Inlay Hints,
//                      References, Document Highlight, Rename.
// All query symbol state without modifying it. Semantic tokens in semanticTokens.ms.

import {
	TransAmDb, dbParse, dbTypeCheck, dbGetCheckedProgram,
	getFileId, getFilePath, getTransitiveDependents, dbGetFileCount, dbGetFilePathByIndex,
	createTransAmDb, dbSetFileText, recordModuleImport
} from "../../transam/index";
import {
	lspJsonString, lspDecodeParams, lspJsonOf, lspUriToPath, lspResponse, lspJsonItems,
} from "../protocol";
import {
	lspFmtLocation, lspFmtTextEdit,
	lspFmtHoverResult, lspFmtDocumentSymbol, lspFmtDocumentHighlight, lspFmtInlayHint,
	lspFmtSignatureParam, lspFmtSignature, lspFmtSignatureHelp,
} from "../format";
import {
	sgFormatHover, sgCollectSymbolsInFile, sgFormatSignature, sgFormatExtensionSignatures,
	sgGetSignatureContext, sgPickActiveOverload, sgCollectInlayHints,
	sgFormatHoverDoc, sgExtractDocComment, sgBuiltinDoc,
	sgQueryAtPosition, sgQueryBySym,
	sgFindCallExprByCalleeLocation, sgFieldDeclLine, FIELD_NO_CONTAINER, sgGetLineOffset, sgIsIdentByte,
	SgDocumentSymbol,
	SgSignatureInfo,
	SgSymbolRef,
	SgInlayHintKind,
} from "../../../checker/suggest";
import { JsonKind, JsonValue } from "std/serialize/json/types";
import { getDynamicField, asInt32, asString, at } from "std/serialize/json/accessors";
import { CheckerContext } from "../../../checker/context";
import { lookupSymbol } from "../../../checker/symbol";
import { Symbol, SymbolKind, SymbolFlag, CallExprData, MemberExprData, NodeKind, Type, TypeKind, ImportDeclData, ExportDeclData, ProgramData, Node } from "../../../ast/node";
import {
	lspExtractPosition, lspDocumentParams, lspRangeParams, lspCursorAt, lspInvalidParams, LspTextDocumentIdentifier,
	dbGetSource, lspEnsureFileLoaded, lspHasBuiltinDoc, documentUri,
} from "./shared";
import { LineIndex } from "../../../utils/sourceLines";
import { boundaryHoverSection, collectBoundaryHints } from "./boundary";
import { lspPositionIn, lspSourcePosition, LspPosition } from "../position";

// ===== Hover =====

export function handleHover(id: string, params: JsonValue, db: TransAmDb): string {
	const cursor = lspExtractPosition(params, db);
	if (!cursor.ok) return lspInvalidParams(id, "textDocument/hover", cursor.error);
	const pos = cursor.value;
	const path = lspUriToPath(pos.uri);

	const program = dbParse(db, path);
	if (program == null) return lspResponse(id, "null");

	const ctx = dbTypeCheck(db, path);
	if (ctx == null) return lspResponse(id, "null");

	const suggest = sgQueryAtPosition(ctx, pos.line, pos.col1);
	if (suggest == null) return lspResponse(id, "null");

	// Overload-aware hover: the symRecord stores the PRIMARY sym (so
	// find-references, goto-def, rename see all call sites as references
	// to a single declaration). For HOVER on an overloaded function call,
	// we want the RESOLVED overload's signature instead — matches the
	// reference's behavior. The truth lives on the CallExpr's
	// `resolvedOverloadIdx` field, set by resolveOverloadCall at check time.
	//
	// Query the AST for a CallExpr whose callee is this exact Identifier
	// position. If found, substitute the winning overload's type into
	// `suggest.symType` before formatting. Non-overloaded calls and
	// Identifier-as-value references fall through unchanged.
	let boundaryOverload = -1;
	if (suggest.kind == SymbolKind.Function && suggest.sym != null
			&& suggest.sym.overloads != null && suggest.sym.overloads.length > 0) {
		// Use the checked program (AST with resolvedOverloadIdx populated).
		// Fall back to the raw parse tree if the checked version is missing.
		let checkedProgram = dbGetCheckedProgram(db, path);
		if (checkedProgram == null) checkedProgram = program;
		const callExpr = sgFindCallExprByCalleeLocation(checkedProgram, pos.line, pos.col1);
		if (callExpr != null) {
			const cd = callExpr.data as CallExprData;
			const idx = cd.resolvedOverloadIdx;
			boundaryOverload = idx > 0 ? idx as int32 : 0;
			if (idx > 0 && idx - 1 < suggest.sym.overloads.length) {
				const winnerSym = suggest.sym.overloads[idx - 1];
				if (winnerSym != null && winnerSym.symbolType != null
						&& winnerSym.symbolType.kind == TypeKind.Function) {
					suggest.symType = winnerSym.symbolType;
				}
			}
		}
	}

	const hoverText = sgFormatHover(suggest);
	// Extract doc comment from the symbol's source file (may differ for cross-file symbols)
	let source = "";
	const modPath = suggest.modulePath;
	if (modPath != null && modPath != "" && modPath != path) {
		lspEnsureFileLoaded(db, modPath);
		source = dbGetSource(db, modPath);
	} else {
		source = dbGetSource(db, path);
	}
	let docLine = suggest.location.line;
	if (suggest.kind == SymbolKind.Property && suggest.sym != null && suggest.sym.location != null && suggest.sym.location.line > 0) {
		const declared = modPath != null && modPath != "" && modPath != path ? dbParse(db, modPath) : program;
		if (declared != null) {
			const fieldLine = sgFieldDeclLine(declared, suggest.sym.location, suggest.name);
			if (fieldLine != FIELD_NO_CONTAINER) docLine = fieldLine;
		}
	}
	let docComment = sgExtractDocComment(source, docLine);
	// Fallback to built-in docs for well-known symbols (MDN-style)
	if (docComment == "" && lspHasBuiltinDoc(db, suggest.sym)) {
		docComment = sgBuiltinDoc(suggest.name, suggest.containerName);
	}
	let hoverDoc = sgFormatHoverDoc(suggest, docComment);
	const boundary = suggest.kind == SymbolKind.Function
		? boundaryHoverSection(db, ctx, suggest.sym, boundaryOverload)
		: "";
	if (boundary != "") {
		hoverDoc = hoverDoc == "" ? boundary : hoverDoc + "\n\n" + boundary;
	}
	// Hover range: highlight the hovered token (0-based line/col for LSP)
	const fileSource = dbGetSource(db, path);
	const lines = LineIndex.build(fileSource);
	const clientLines = LineIndex.buildLsp(fileSource);
	// The range is the identifier under the cursor, wherever inside it the cursor sits.
	const lineStart = sgGetLineOffset(fileSource, pos.line) - 1;
	let startCol = pos.col1;
	while (startCol > 1 && sgIsIdentByte(fileSource.byteAt(lineStart + startCol - 1))) startCol -= 1;
	let endCol = startCol;
	while (lineStart + endCol < fileSource.byteLength && sgIsIdentByte(fileSource.byteAt(lineStart + endCol))) endCol += 1;
	if (endCol == startCol) endCol = startCol + suggest.name.byteLength;
	const from = lspPositionIn(lines, clientLines, fileSource, pos.line, startCol);
	const to = lspPositionIn(lines, clientLines, fileSource, pos.line, endCol);
	return lspResponse(id, lspFmtHoverResult(hoverText, hoverDoc, from.line, from.character, to.character));
}

// ===== Document Symbol =====

function lspDocumentSymbolKind(kind: SymbolKind, isMutable: boolean): int32 {
	return match (kind) {
		SymbolKind.Variable when isMutable => 13,
		SymbolKind.Variable => 14,
		SymbolKind.Function => 12,
		SymbolKind.Class => 5,
		SymbolKind.Actor => 5,
		SymbolKind.Interface => 11,
		SymbolKind.Enum => 10,
		SymbolKind.TypeAlias => 26,  // TypeParameter (was 25=Operator, wrong)
		SymbolKind.Method => 6,
		SymbolKind.Property => 7,
		SymbolKind.Struct => 23,
		SymbolKind.Macro => 12,
		_ => 13,
	};
}

function formatDocumentSymbolArray(symbols: SgDocumentSymbol[], source: string, lines: LineIndex, clientLines: LineIndex): string {
	const items: string[] = [];
	for (const sym of symbols) {
		const kindNum = lspDocumentSymbolKind(sym.kind, sym.isMutable);
		const from = lspPositionIn(lines, clientLines, source, sym.location.line, sym.location.column);
		const to = lspPositionIn(lines, clientLines, source, sym.location.line, sym.location.column + sym.name.byteLength);
		let childrenJson = "";
		if (sym.children.length > 0) {
			childrenJson = formatDocumentSymbolArray(sym.children, source, lines, clientLines);
		}
		items.push(lspFmtDocumentSymbol(sym.name, kindNum, sym.detail, from.line, from.character, to.character, childrenJson));
	}
	return "[" + items.join(",") + "]";
}

export function handleDocumentSymbol(id: string, params: JsonValue, db: TransAmDb): string {
	const document = lspDocumentParams(params);
	if (!document.ok) return lspInvalidParams(id, "textDocument/documentSymbol", document.error);
	const uri = document.value.textDocument.uri;
	const path = lspUriToPath(uri);

	const program = dbParse(db, path);
	if (program == null) return lspResponse(id, "[]");

	const ctx = dbTypeCheck(db, path);
	if (ctx == null) return lspResponse(id, "[]");

	const symbols = sgCollectSymbolsInFile(ctx, program);
	const source = dbGetSource(db, path);
	return lspResponse(id, formatDocumentSymbolArray(symbols, source, LineIndex.build(source), LineIndex.buildLsp(source)));
}

// ===== Signature Help =====

export function handleSignatureHelp(id: string, params: JsonValue, db: TransAmDb): string {
	const cursor = lspExtractPosition(params, db);
	if (!cursor.ok) return lspInvalidParams(id, "textDocument/signatureHelp", cursor.error);
	const pos = cursor.value;
	const path = lspUriToPath(pos.uri);
	const source = dbGetSource(db, path);
	if (source == "") return lspResponse(id, "null");

	// Run type check first so nodeType is populated — sgPickActiveOverload
	// reads arg.nodeType to score candidates. Using dbParse (raw tree) would
	// give null nodeTypes and the scoring would always pick the primary.
	const ctx = dbTypeCheck(db, path);
	if (ctx == null) return lspResponse(id, "null");

	// AST-based signature context (with text-based fallback for incomplete source)
	// Prefer the CHECKED program (has nodeType set on arguments) over the raw
	// parse tree — overload scoring needs the argument types.
	let program = dbGetCheckedProgram(db, path);
	if (program == null) program = dbParse(db, path);
	const sigCtx = sgGetSignatureContext(program, source, pos.line, pos.col);
	if (sigCtx.calleeName == "") return lspResponse(id, "null");

	// The checked call names its callee and receiver; the text scan of an incomplete call has
	// only spellings, so it is the one path that looks a name up in module scope.
	let receiverSym: Symbol | null = null;
	let receiverType: Type | null = null;
	let calleeSym: Symbol | null = null;
	if (sigCtx.callNode != null) {
		const callee = (sigCtx.callNode.data as CallExprData).callee;
		if (callee.kind == NodeKind.MemberExpr) {
			const receiver = (callee.data as MemberExprData).object;
			receiverSym = receiver.resolvedSym;
			receiverType = receiver.nodeType;
		}
		calleeSym = callee.resolvedSym != null ? callee.resolvedSym : sigCtx.callNode.resolvedSym;
	} else {
		if (sigCtx.receiverName != "") {
			receiverSym = lookupSymbol(ctx.table, sigCtx.receiverName);
			receiverType = receiverSym != null ? receiverSym.symbolType : null;
		}
		calleeSym = lookupSymbol(ctx.table, sigCtx.calleeName);
	}

	// For member calls (receiver.method()), try extension-based signatures first
	let sigs: SgSignatureInfo[] = [];
	let activeSignature = 0;
	if (receiverType != null) {
		sigs = sgFormatExtensionSignatures(ctx, sigCtx.calleeName, receiverType, receiverSym);
	}
	// Fallback: the callee's own symbol (direct calls + non-extension methods)
	if (sigs.length == 0) {
		if (calleeSym == null) return lspResponse(id, "null");
		sigs = sgFormatSignature(calleeSym);
		// Overload narrowing: pick the signature whose param types best match
		// the already-typed arguments at the cursor position. Without this,
		// the LSP always highlights the primary (first) overload, so typing
		// `createNodeAt(NodeKind.StringLiteral, ...)` shows the NumberLiteral
		// signature hint — misleading for macro authors.
		activeSignature = sgPickActiveOverload(sigCtx.callNode, calleeSym);
	}
	if (sigs.length == 0) return lspResponse(id, "null");

	const sigItems: string[] = [];
	for (const sig of sigs) {
		const params: string[] = [];
		for (const label of sig.paramLabels) {
			params.push(lspFmtSignatureParam(label));
		}
		sigItems.push(lspFmtSignature(sig.label, "[" + params.join(",") + "]"));
	}

	return lspResponse(id, lspFmtSignatureHelp("[" + sigItems.join(",") + "]", activeSignature, sigCtx.activeParam));
}

// ===== Inlay Hints =====

export function handleInlayHint(id: string, params: JsonValue, db: TransAmDb): string {
	const decoded = lspRangeParams(params);
	if (!decoded.ok) return lspInvalidParams(id, "textDocument/inlayHint", decoded.error);
	const uri = decoded.value.textDocument.uri;
	const path = lspUriToPath(uri);

	const range = decoded.value.range;
	const source = dbGetSource(db, path);
	const startLine = lspSourcePosition(source, range.start.line + 1, range.start.character).line;
	const endLine = lspSourcePosition(source, range.end.line + 1, range.end.character).line;

	const ctx = dbTypeCheck(db, path);
	if (ctx == null) return lspResponse(id, "[]");

	// Use checked program (has resolvedSym/nodeType on AST nodes).
	// Raw dbParse tree lacks resolved info — scope lookups find wrong symbols.
	const program = dbGetCheckedProgram(db, path);
	if (program == null) return lspResponse(id, "[]");

	const hintsList = sgCollectInlayHints(ctx, program, startLine, endLine);

	const crossings = collectBoundaryHints(db, ctx, program, startLine, endLine);
	if (hintsList.length == 0 && crossings.length == 0) {
		return lspResponse(id, "[]");
	}

	const hints: string[] = [];
	const lines = LineIndex.build(source);
	const clientLines = LineIndex.buildLsp(source);
	for (const c of crossings) {
		const at = lspPositionIn(lines, clientLines, source, c.line, c.col);
		hints.push(
			lspFmtInlayHint(at.line, at.character, c.label, null, false, true),
		);
	}
	for (const h of hintsList) {
		// LSP InlayHintKind: 1 = Type, 2 = Parameter
		// Exception hints map to Type kind (1) with paddingLeft
		let lspKind = 2;
		if (h.hintKind == SgInlayHintKind.Type || h.hintKind == SgInlayHintKind.Exception) {
			lspKind = 1;
		}
		// Type hints (`: T`) sit right after an identifier whose source already
		// has a separator (space, `=`, `;`) following it — no extra padding.
		// Exception hints (`throws E`) need a leading space to separate from
		// the preceding identifier or `try` keyword.
		// Parameter hints (`name:`) need a trailing space to separate from the
		// following argument expression.
		const padLeft = h.hintKind == SgInlayHintKind.Exception;
		const padRight = h.hintKind == SgInlayHintKind.Parameter;
		const at = lspPositionIn(lines, clientLines, source, h.line, h.col);
		hints.push(lspFmtInlayHint(at.line, at.character, h.label, lspKind, padLeft, padRight));
	}
	return lspResponse(id, "[" + hints.join(",") + "]");
}

// ===== References =====

function lspRefEnd(ref: SgSymbolRef): int32 {
	return ref.col + (ref.nameLen as int32);
}

// Reference positions are unique per file; line and column pack into one key without collisions.
function lspRefKey(ref: SgSymbolRef): int64 {
	return ((ref.line as int64) << 32) | (ref.col as int64);
}

interface LspReferenceContext {
	includeDeclaration: boolean;
}

interface LspReferenceParams {
	textDocument: LspTextDocumentIdentifier;
	position: LspPosition;
	context: LspReferenceContext;
}

function pushUniqueLocations(items: string[], uri: string, source: string, refs: SgSymbolRef[], includeDeclaration: boolean): void {
	const seen: HashSet<int64> = new HashSet<int64>();
	if (!includeDeclaration) {
		for (const ref of refs) {
			if (ref.isDecl) seen.add(lspRefKey(ref));
		}
	}
	const lines = LineIndex.build(source);
	const clientLines = LineIndex.buildLsp(source);
	for (const ref of refs) {
		const key = lspRefKey(ref);
		if (seen.has(key)) continue;
		seen.add(key);
		const from = lspPositionIn(lines, clientLines, source, ref.line, ref.col);
		const to = lspPositionIn(lines, clientLines, source, ref.line, lspRefEnd(ref));
		items.push(lspFmtLocation(uri, from.line, from.character, to.line, to.character));
	}
}

function dependentPaths(db: TransAmDb, path: string): string[] {
	const targetFileId = getFileId(db.fileInput, path);
	const paths: string[] = [];
	if (targetFileId < 0) return paths;
	for (const depId of getTransitiveDependents(db.moduleDeps, targetFileId)) paths.push(getFilePath(db.fileInput, depId));
	return paths;
}

function loadedPaths(db: TransAmDb): string[] {
	const paths: string[] = [];
	const fileCount = dbGetFileCount(db);
	for (let fi: int32 = 0; fi < fileCount; fi++) paths.push(dbGetFilePathByIndex(db, fi));
	return paths;
}

function spellsName(source: string, name: string): boolean {
	if (name == "") return false;
	let from = 0;
	while (true) {
		const at = source.indexOf(name, from);
		if (at < 0) return false;
		const end = at + name.byteLength;
		if ((at == 0 || !sgIsIdentByte(source.byteAt(at - 1))) && (end >= source.byteLength || !sgIsIdentByte(source.byteAt(end)))) return true;
		from = at + 1;
	}
}

function staysInOwnFile(sym: Symbol): boolean {
	if (sym.symbolKind == SymbolKind.Parameter) return true;
	return sym.symbolKind == SymbolKind.Variable && !sym.symFlags.has(SymbolFlag.Global) && !sym.symFlags.has(SymbolFlag.Exported);
}

function spellsAny(source: string, names: string[]): boolean {
	for (const name of names) {
		if (spellsName(source, name)) return true;
	}
	return false;
}

// Names the file binds one of `names` under, in an import or a re-export specifier; null when a binding is `default`.
function aliasesIn(program: Node | null, names: string[]): string[] | null {
	const found: string[] = [];
	if (program == null || program.kind != NodeKind.Program) return found;
	for (const stmt of (program.data as ProgramData).programStmts) {
		const decl = stmt.kind == NodeKind.ExportDecl ? (stmt.data as ExportDeclData).exportedDecl : stmt;
		if (decl.kind != NodeKind.ImportDecl) continue;
		const imp = decl.data as ImportDeclData;
		for (let i = 0; i < imp.importNames.length && i < imp.importAliases.length; i += 1) {
			if (names.indexOf(imp.importNames[i]) < 0 || imp.importAliases[i] == imp.importNames[i]) continue;
			if (imp.importAliases[i] == "default") return null;
			found.push(imp.importAliases[i]);
		}
	}
	return found;
}

function filesSpellingName(db: TransAmDb, sym: Symbol | null, spelled: string[], paths: string[]): string[] {
	if (sym == null || staysInOwnFile(sym)) return [];
	if (sym.modulePath == "") throw new Error("internal: symbol '" + sym.name + "' has no module path, so the files that can hold it are unknown");
	if (dbGetSource(db, sym.modulePath).indexOf("export default") >= 0) return paths;
	const names = spelled.slice();
	if (names.indexOf(sym.name) < 0) names.push(sym.name);
	const expanded = new HashSet<string>();
	let grew = true;
	while (grew) {
		grew = false;
		for (const path of paths) {
			if (expanded.has(path) || !spellsAny(dbGetSource(db, path), names)) continue;
			expanded.add(path);
			const aliases = aliasesIn(dbParse(db, path), names);
			if (aliases == null) return paths;
			for (const alias of aliases) {
				if (names.indexOf(alias) < 0) {
					names.push(alias);
					grew = true;
				}
			}
		}
	}
	const kept: string[] = [];
	for (const path of paths) {
		if (spellsAny(dbGetSource(db, path), names)) kept.push(path);
	}
	return kept;
}

export function handleReferences(id: string, params: JsonValue, db: TransAmDb, candidates: string[] | null = null): string {
	const decoded = lspDecodeParams<LspReferenceParams>(params);
	if (!decoded.ok) return lspInvalidParams(id, "textDocument/references", decoded.error);
	const includeDeclaration = decoded.value.context.includeDeclaration;
	const cursor = lspCursorAt(db, decoded.value.textDocument.uri, decoded.value.position);
	if (!cursor.ok) return lspInvalidParams(id, "textDocument/references", cursor.error);
	const pos = cursor.value;
	const path = lspUriToPath(pos.uri);

	const ctx = dbTypeCheck(db, path);
	if (ctx == null) return lspResponse(id, "[]");

	const suggest = sgQueryAtPosition(ctx, pos.line, pos.col1);
	if (suggest == null) return lspResponse(id, "[]");

	const items: string[] = [];

	// Search current file via symbol identity (no false positives from shadowing)
	pushUniqueLocations(items, pos.uri, dbGetSource(db, path), sgQueryBySym(ctx, suggest.sym), includeDeclaration);

	for (const otherPath of filesSpellingName(db, suggest.sym, [suggest.name], candidates != null ? candidates : dependentPaths(db, path))) {
		if (otherPath == "" || otherPath == path) continue;
		const otherCtx = dbTypeCheck(db, otherPath);
		if (otherCtx == null) continue;
		pushUniqueLocations(
			items, documentUri(otherPath), dbGetSource(db, otherPath),
			sgQueryBySym(otherCtx, suggest.sym), includeDeclaration,
		);
	}

	return lspResponse(id, "[" + items.join(",") + "]");
}

// ===== Document Highlight =====

export function handleDocumentHighlight(id: string, params: JsonValue, db: TransAmDb): string {
	const cursor = lspExtractPosition(params, db);
	if (!cursor.ok) return lspInvalidParams(id, "textDocument/documentHighlight", cursor.error);
	const pos = cursor.value;
	const path = lspUriToPath(pos.uri);

	const ctx = dbTypeCheck(db, path);
	if (ctx == null) return lspResponse(id, "[]");

	const suggest = sgQueryAtPosition(ctx, pos.line, pos.col1);
	if (suggest == null) return lspResponse(id, "[]");

	const source = dbGetSource(db, path);
	const refs = sgQueryBySym(ctx, suggest.sym);
	const highlights: string[] = [];
	const lines = LineIndex.build(source);
	const clientLines = LineIndex.buildLsp(source);
	for (const ref of refs) {
		const from = lspPositionIn(lines, clientLines, source, ref.line, ref.col);
		const to = lspPositionIn(lines, clientLines, source, ref.line, lspRefEnd(ref));
		highlights.push(lspFmtDocumentHighlight(from.line, from.character, to.character, 1));
	}
	return lspResponse(id, "[" + highlights.join(",") + "]");
}

// ===== Rename =====

function buildTextEdits(refs: SgSymbolRef[], newName: string, source: string): string {
	if (refs.length == 0) return "";
	const edits: string[] = [];
	const lines = LineIndex.build(source);
	const clientLines = LineIndex.buildLsp(source);
	for (const ref of refs) {
		const from = lspPositionIn(lines, clientLines, source, ref.line, ref.col);
		const to = lspPositionIn(lines, clientLines, source, ref.line, lspRefEnd(ref));
		edits.push(lspFmtTextEdit(from.line, from.character, to.character, newName));
	}
	return "[" + edits.join(",") + "]";
}

// Build TextEdit array for refs in a single file (sym identity for current file)
function buildFileEditsBySym(ctx: CheckerContext, sym: Symbol | null, newName: string, source: string): string {
	return buildTextEdits(sgQueryBySym(ctx, sym), newName, source);
}

// Build TextEdit array for refs to a symbol imported into another file: an import imports the
// exporter's own symbol, so identity finds it; a use under another local name (`f as g`) keeps its name.
function buildFileEditsOfImport(ctx: CheckerContext, sym: Symbol | null, name: string, newName: string, source: string): string {
	const refs: SgSymbolRef[] = [];
	for (const ref of sgQueryBySym(ctx, sym)) {
		if (ref.name == name) refs.push(ref);
	}
	return buildTextEdits(refs, newName, source);
}

// Renaming a use of `import { f as g }` renames the local binding: the `g` uses and the `g` of the
// specifier. The export and the other importers keep `f`. Null when the cursor is not on an import alias bound on one line.
function renameImportAlias(db: TransAmDb, path: string, ctx: CheckerContext, sym: Symbol, alias: string, newName: string, source: string): string | null {
	const program = dbParse(db, path);
	if (program == null) return null;
	const symRefs = sgQueryBySym(ctx, sym);
	let specifierFound = false;
	for (const stmt of (program.data as ProgramData).programStmts) {
		const decl = stmt.kind == NodeKind.ExportDecl ? (stmt.data as ExportDeclData).exportedDecl : stmt;
		if (decl.kind != NodeKind.ImportDecl) continue;
		const imp = decl.data as ImportDeclData;
		for (let i = 0; i < imp.importAliases.length && i < imp.aliasLocations.length; i += 1) {
			if (imp.importAliases[i] != alias) continue;
			const at = imp.aliasLocations[i];
			for (const ref of symRefs) {
				if (ref.line == at.line && ref.col == at.column && ref.name == alias) specifierFound = true;
			}
		}
	}
	if (!specifierFound) return null;
	const refs: SgSymbolRef[] = [];
	for (const ref of symRefs) {
		if (ref.name == alias) refs.push(ref);
	}
	return buildTextEdits(refs, newName, source);
}

interface LspRenameParams {
	textDocument: LspTextDocumentIdentifier;
	position: LspPosition;
	newName: string;
}

export function handleRename(id: string, params: JsonValue, db: TransAmDb, candidates: string[] | null = null): string {
	const decoded = lspDecodeParams<LspRenameParams>(params);
	if (!decoded.ok) return lspInvalidParams(id, "textDocument/rename", decoded.error);
	const cursor = lspCursorAt(db, decoded.value.textDocument.uri, decoded.value.position);
	if (!cursor.ok) return lspInvalidParams(id, "textDocument/rename", cursor.error);
	const pos = cursor.value;
	const path = lspUriToPath(pos.uri);

	const newName = decoded.value.newName;
	if (newName == "") return lspResponse(id, "null");

	const ctx = dbTypeCheck(db, path);
	if (ctx == null) return lspResponse(id, "null");

	const suggest = sgQueryAtPosition(ctx, pos.line, pos.col1);
	if (suggest == null) return lspResponse(id, "null");

	if (suggest.sym != null && suggest.sym.symbolKind != SymbolKind.EnumMember && suggest.name != suggest.sym.name) {
		const aliasEdits = renameImportAlias(db, path, ctx, suggest.sym, suggest.name, newName, dbGetSource(db, path));
		if (aliasEdits != null) return lspResponse(id, "{\"changes\":{" + lspJsonString(pos.uri) + ":" + aliasEdits + "}}");
	}

	// Collect edits across all files
	const changes: string[] = [];

	// Current file — use sym identity
	const curEdits = buildFileEditsBySym(ctx, suggest.sym, newName, dbGetSource(db, path));
	if (curEdits.byteLength > 0) {
		changes.push(lspJsonString(pos.uri) + ":" + curEdits);
	}

	for (const otherPath of filesSpellingName(db, suggest.sym, [suggest.name], candidates != null ? candidates : loadedPaths(db))) {
		if (otherPath == path) continue;
		const otherCtx = dbTypeCheck(db, otherPath);
		if (otherCtx == null) continue;
		const otherEdits = buildFileEditsOfImport(otherCtx, suggest.sym, suggest.name, newName, dbGetSource(db, otherPath));
		if (otherEdits.byteLength > 0) {
			changes.push(lspJsonString(documentUri(otherPath)) + ":" + otherEdits);
		}
	}

	if (changes.length == 0) return lspResponse(id, "null");

	return lspResponse(id, "{\"changes\":{" + changes.join(",") + "}}");
}

function referencesRows(db: TransAmDb, uri: string, line: int32, character: int32, context: string): string {
	const params = `{"textDocument":{"uri":${lspJsonString(uri)}},"position":{"line":${line},"character":${character}}${context}}`;
	const rows: string[] = [];
	for (const item of lspJsonItems(lspJsonOf(handleReferences("1", lspJsonOf(params), db)).result)) {
		const start = item.range.start;
		rows.push(`${item.uri.asString()} ${start.line.asInt32(-1)}:${start.character.asInt32(-1)}`);
	}
	return rows.join(", ");
}

const INCLUDE = ",\"context\":{\"includeDeclaration\":true}";
const EXCLUDE = ",\"context\":{\"includeDeclaration\":false}";

function declarationFlagDb(): TransAmDb {
	const db = createTransAmDb();
	dbSetFileText(db, "/incl/main.ms", "const value = 1;\nconst result = value;\nfunction shadow() { const value = 2; return value; }\nconst again = value;");
	return db;
}

test "references leave out the declaration only when includeDeclaration is false" {
	const db = declarationFlagDb();
	const uri = "file:///incl/main.ms";
	const everything = `${uri} 0:6, ${uri} 1:15, ${uri} 3:14`;
	const uses = `${uri} 1:15, ${uri} 3:14`;
	assert referencesRows(db, uri, 0, 6, INCLUDE) == everything, referencesRows(db, uri, 0, 6, INCLUDE);
	assert referencesRows(db, uri, 0, 6, EXCLUDE) == uses, referencesRows(db, uri, 0, 6, EXCLUDE);
	assert referencesRows(db, uri, 1, 15, INCLUDE) == everything, referencesRows(db, uri, 1, 15, INCLUDE);
	assert referencesRows(db, uri, 1, 15, EXCLUDE) == uses, referencesRows(db, uri, 1, 15, EXCLUDE);
}

test "references refuse a request without a boolean includeDeclaration" {
	const db = declarationFlagDb();
	const bodies = [
		"",
		",\"context\":{}",
		",\"context\":null",
		",\"context\":true",
		",\"context\":{\"includeDeclaration\":null}",
		",\"context\":{\"includeDeclaration\":\"false\"}",
		",\"context\":{\"includeDeclaration\":0}",
	];
	for (const context of bodies) {
		const params = `{"textDocument":{"uri":"file:///incl/main.ms"},"position":{"line":0,"character":6}${context}}`;
		const response = handleReferences("7", lspJsonOf(params), db);
		assert lspJsonOf(response).id.asInt32(-1) == 7, context;
		assert lspJsonOf(response).error.code.asInt32(-1) == -32602, context;
		assert lspJsonOf(response).error.message.asString().indexOf("includeDeclaration") >= 0
			|| lspJsonOf(response).error.message.asString().indexOf("context") >= 0, context;
		const answer = lspJsonOf(response);
		assert answer.kind == JsonKind.Object && answer.keys.indexOf("result") < 0, context;
	}
}

test "references of a shadowing local drop only its own declaration" {
	const db = declarationFlagDb();
	const uri = "file:///incl/main.ms";
	assert referencesRows(db, uri, 2, 29, EXCLUDE) == `${uri} 2:44`, referencesRows(db, uri, 2, 29, EXCLUDE);
	assert referencesRows(db, uri, 2, 29, INCLUDE) == `${uri} 2:26, ${uri} 2:44`, referencesRows(db, uri, 2, 29, INCLUDE);
}

function declarationFlagImportDb(): TransAmDb {
	const db = createTransAmDb();
	dbSetFileText(db, "/incl/dep.ms", "export function f(): int32 { return 1; }");
	dbSetFileText(db, "/incl/user.ms", "import { f as g } from \"./dep\";\nexport const t = g();");
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, "/incl/user.ms"), getFileId(db.fileInput, "/incl/dep.ms"));
	return db;
}

test "an import alias and its uses stay references when the exporter's declaration is left out" {
	const db = declarationFlagImportDb();
	const dep = "file:///incl/dep.ms";
	const user = "file:///incl/user.ms";
	const imports = `${user} 0:9, ${user} 0:14, ${user} 1:17`;
	assert referencesRows(db, dep, 0, 16, INCLUDE) == `${dep} 0:16, ${imports}`, referencesRows(db, dep, 0, 16, INCLUDE);
	assert referencesRows(db, dep, 0, 16, EXCLUDE) == imports, referencesRows(db, dep, 0, 16, EXCLUDE);
	assert referencesRows(db, user, 1, 17, EXCLUDE) == imports, referencesRows(db, user, 1, 17, EXCLUDE);
}

function candidateDb(): TransAmDb {
	const db = createTransAmDb();
	dbSetFileText(db, "/cand/lib.ms", "export function f(): int32 { return 1; }");
	for (const name of ["kept", "dropped"]) {
		dbSetFileText(db, `/cand/${name}.ms`, `import { f } from "./lib";\nexport const ${name} = f();`);
		recordModuleImport(db.moduleDeps, getFileId(db.fileInput, `/cand/${name}.ms`), getFileId(db.fileInput, "/cand/lib.ms"));
	}
	return db;
}

test "references and rename cover the candidates they are given instead of the dependents the db holds" {
	const db = candidateDb();
	const lib = "file:///cand/lib.ms";
	const params = `{"textDocument":{"uri":"${lib}"},"position":{"line":0,"character":16},"context":{"includeDeclaration":true},"newName":"g"}`;
	const held = handleReferences("1", lspJsonOf(params), db) + handleRename("2", lspJsonOf(params), db);
	assert held.indexOf("kept.ms") >= 0 && held.indexOf("dropped.ms") >= 0, held;
	const scoped = handleReferences("1", lspJsonOf(params), db, ["/cand/kept.ms"]) + handleRename("2", lspJsonOf(params), db, ["/cand/kept.ms"]);
	assert scoped.indexOf("kept.ms") >= 0, scoped;
	assert scoped.indexOf("dropped.ms") < 0, scoped;
	const none = handleReferences("1", lspJsonOf(params), db, []) + handleRename("2", lspJsonOf(params), db, []);
	assert none.indexOf("kept.ms") < 0 && none.indexOf("lib.ms") >= 0, none;
}

test "hover on a value checked with satisfies shows the operand's own type" {
	const db = createTransAmDb();
	dbSetFileText(db, "/sat/main.ms", "type Kind = \"circle\" | \"square\";\nconst k = \"circle\" satisfies Kind;\nconsole.log(k);");
	const r = handleHover("1", lspJsonOf(`{"textDocument":{"uri":"file:///sat/main.ms"},"position":{"line":1,"character":6}}`), db);
	assert r.indexOf("const k: \\\"circle\\\"") >= 0 || r.indexOf("k: \\\"circle\\\"") >= 0, r;
}
