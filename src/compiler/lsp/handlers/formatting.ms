// LSP Handlers — Code Actions (quick fixes) and Document Formatting.

import {
	TransAmDb, dbParse, createTransAmDb, dbSetFileText, dbTypeCheck
} from "../../transam/index";
import { writeStderr } from "std/io";
import { lspJsonString, lspDecodeParams, lspJsonOf, lspUriToPath, lspResponse, lspErrorResponse, lspJsonItems } from "../protocol";
import { JsonKind, JsonValue } from "std/serialize/json/types";
import { getDynamicField, asInt32, asString, at } from "std/serialize/json/accessors";
import { parseJson } from "std/serialize/json/parser";
import { stringify } from "std/serialize/json/stringify";
import { lspFmtMultiLineTextEdit, lspFmtQuickFix, lspFmtTextEdit } from "../format";
import { formatNode } from "../../fmt/printer";
import { FormatOptions } from "../../fmt/options";
import { FmtPos, StatementRun, formatRunEdits, rangeStatements, lineOffset } from "../../fmt/edit";
import { LineIndex, lineStart } from "../../../utils/sourceLines";
import { lspByteColumnIn, lspSourcePosition, lspPositionAt as positionAtByte, LspPosition } from "../position";
import { checkLossless } from "../../fmt/lossless";
import { ByteEdit, diffTextEdits } from "../../fmt/textEdit";
import { registerCoreParsers } from "../../../parser/statements/core";
import { parseSource } from "../../../parser/statements/validation";
import { dbGetSource, lspDocumentParams, lspRangeParams, lspCheckPosition, lspInvalidParams, LspTextDocumentIdentifier } from "./shared";
import { getFormatOptions } from "./diagnostics";
import { splitLines, detectLineIndent, indentFault } from "./formatLint";
import { createDefineTable } from "../../defines";


// ===== Formatting =====

let _fmtParsersRegistered = false;

// ===== Code Actions =====
// Quick fixes for format violations — "Fix: Use tabs" etc.
let _codeActionFmtSource = "";
let _codeActionFmtOptions = "";
let _codeActionFmtEdits: ByteEdit[] = [];
let _codeActionFmtText = "";

function formatEditsOf(source: string, options: FormatOptions): ByteEdit[] {
	const key = `${options.printWidth}/${options.tabWidth}/${options.useTabs}/${options.singleQuote}`;
	if (_codeActionFmtSource == source && _codeActionFmtOptions == key) return _codeActionFmtEdits;
	_codeActionFmtSource = source;
	_codeActionFmtOptions = key;
	_codeActionFmtEdits = [];
	_codeActionFmtText = "";
	if (!_fmtParsersRegistered) {
		registerCoreParsers();
		_fmtParsersRegistered = true;
	}
	const parsed = parseSource(source, createDefineTable());
	if (!parsed.ok) {
		writeStderr(`[LSP-FMT] code action: source does not parse: ${parsed.error}\n`);
		return _codeActionFmtEdits;
	}
	options.source = source;
	const printed = formatNode(parsed.value, options);
	if (!printed.ok) {
		writeStderr(`[LSP-FMT] code action: ${printed.error}\n`);
		return _codeActionFmtEdits;
	}
	const kept = checkLossless(source, printed.value);
	if (!kept.ok) {
		writeStderr(`[LSP-FMT] code action: fmt refused: ${kept.error}\n`);
		return _codeActionFmtEdits;
	}
	_codeActionFmtEdits = diffTextEdits(source, printed.value);
	_codeActionFmtText = printed.value;
	return _codeActionFmtEdits;
}

function lastNewline(text: string): int32 {
	for (let k = text.byteLength - 1; k >= 0; k -= 1) {
		if (text.byteAt(k) == "\n".code) return k;
	}
	return -1;
}

function formattedLineStart(from: int32, edits: ByteEdit[]): int32 {
	let shift = 0;
	for (const e of edits) {
		if (e.end <= from) {
			shift += e.newText.byteLength - (e.end - e.start);
		} else if (e.start < from) {
			const nl = lastNewline(e.newText);
			return nl < 0 ? -1 : e.start + shift + nl + 1;
		} else break;
	}
	return from + shift;
}

function formattedLine(text: string, start: int32): string {
	let end = start;
	while (end < text.byteLength && text.byteAt(end) != "\n".code) end += 1;
	if (end > start && text.byteAt(end - 1) == "\r".code) end -= 1;
	return text.byteSlice(start, end);
}

export function handleCodeAction(id: string, params: JsonValue, db: TransAmDb): string {
	const decoded = lspRangeParams(params);
	if (!decoded.ok) return lspInvalidParams(id, "textDocument/codeAction", decoded.error);
	const uri = decoded.value.textDocument.uri;
	const path = lspUriToPath(uri);
	const source = dbGetSource(db, path);
	if (source == "") return lspResponse(id, "[]");

	const startLine = decoded.value.range.start.line;

	const lines = splitLines(source);
	if (startLine < 0 || startLine >= lines.length) return lspResponse(id, "[]");

	const line = lines[startLine];
	const info = detectLineIndent(line);
	const actions: string[] = [];

	// Check if this line has a format violation
	const options = getFormatOptions(db, path);
	const hasIndentIssue = indentFault(line, info, options.useTabs) !== null;
	const hasTrailingWs = info.trailStart < line.length && info.trailStart > 0;

	if (hasIndentIssue || hasTrailingWs) {
		const from = lineOffset(source, (startLine + 1) as int32);
		const to = from + line.byteLength;
		const at = formattedLineStart(from, formatEditsOf(source, options));
		const fixed = at < 0 ? line : formattedLine(_codeActionFmtText, at);
		if (fixed != line) {
			const proposed = source.byteSlice(0, from) + fixed + source.byteSlice(to, source.byteLength);
			if (!checkLossless(source, proposed).ok) return lspResponse(id, "[]");
			const edit = lspFmtTextEdit(startLine, 0, line.length, fixed);
			const changesJson = "{" + lspJsonString(uri) + ":[" + edit + "]}";
			const title = hasIndentIssue ? "Fix: Reformat this line" : "Fix: Remove trailing whitespace";
			actions.push(lspFmtQuickFix(title, changesJson));
		}
	}

	return lspResponse(id, "[" + actions.join(",") + "]");
}

export function handleFormatting(id: string, params: JsonValue, db: TransAmDb): string {
	const t0 = performance.now();
	const document = lspDocumentParams(params);
	if (!document.ok) return lspInvalidParams(id, "textDocument/formatting", document.error);
	const uri = document.value.textDocument.uri;
	const path = lspUriToPath(uri);
	const source = dbGetSource(db, path);
	if (source == "") return lspResponse(id, "[]");

	const t1 = performance.now();
	const program = dbParse(db, path);
	if (program == null) return lspResponse(id, "[]");
	const t2 = performance.now();

	const options = getFormatOptions(db, path);
	options.source = source;
	const printed = formatNode(program, options);
	if (!printed.ok) return lspErrorResponse(id, -32603, printed.error);
	const formatted = printed.value;
	const kept = checkLossless(source, formatted);
	if (!kept.ok) return lspErrorResponse(id, -32603, "fmt refused: " + kept.error);
	const t4 = performance.now();

	writeStderr(`[LSP-FMT] ${path} parse=${t2 - t1}ms print=${t4 - t2}ms source=${source.byteLength}b\n`);

	if (formatted.byteLength == source.byteLength && formatted == source) return lspResponse(id, "[]");

	const edits = textEditsJson(source, diffTextEdits(source, formatted), 0);
	if (!edits.ok) return lspErrorResponse(id, -32603, edits.error);
	writeStderr(`[LSP-FMT] total=${performance.now() - t0}ms\n`);
	return lspResponse(id, "[" + edits.value + "]");
}

function lspPositionAt(lines: LineIndex, source: string, offset: int32): Result<LspPosition, string> {
	if (offset < 0 || offset > source.byteLength) return Result.err(`Formatting edit offset ${offset} is outside the document`);
	const position = positionAtByte(lines, source, offset);
	const column = offset - lines.lineStart(position.line + 1) + 1;
	if (lspByteColumnIn(lines, source, position.line + 1, position.character) != column) return Result.err(`Formatting edit offset ${offset} has no UTF-16 position`);
	return Result.ok(position);
}

// Edits are byte offsets into a slice of `source` starting at `base`.
function textEditsJson(source: string, edits: ByteEdit[], base: int32): Result<string, string> {
	const lines = LineIndex.buildLsp(source);
	const items: string[] = [];
	for (const edit of edits) {
		const from = try lspPositionAt(lines, source, base + edit.start);
		const to = try lspPositionAt(lines, source, base + edit.end);
		items.push(lspFmtMultiLineTextEdit(from.line, from.character, to.line, to.character, edit.newText));
	}
	return Result.ok(items.join(","));
}

function formattingBytePosition(source: string, position: LspPosition): FmtPos {
	const at = lspSourcePosition(source, position.line + 1, position.character);
	return { line: at.line, column: at.column };
}

export function handleRangeFormatting(id: string, params: JsonValue, db: TransAmDb): string {
	const decoded = lspRangeParams(params);
	if (!decoded.ok) return lspInvalidParams(id, "textDocument/rangeFormatting", decoded.error);
	const uri = decoded.value.textDocument.uri;
	const path = lspUriToPath(uri);
	const source = dbGetSource(db, path);
	if (source == "") return lspResponse(id, "[]");

	const from = formattingBytePosition(source, decoded.value.range.start);
	const to = formattingBytePosition(source, decoded.value.range.end);

	if (!_fmtParsersRegistered) {
		registerCoreParsers();
		_fmtParsersRegistered = true;
	}
	const parsed = parseSource(source, createDefineTable());
	if (!parsed.ok) return lspResponse(id, "[]");
	const stmts = rangeStatements(parsed.value, from, to);
	if (!stmts.ok) return lspErrorResponse(id, -32603, stmts.error);
	if (stmts.value == null) return lspResponse(id, "[]");

	return formatRunResponse(id, source, db, path, stmts.value);
}

function formatRunResponse(id: string, source: string, db: TransAmDb, path: string, run: StatementRun): string {
	const edits = formatRunEdits(run, source, getFormatOptions(db, path));
	if (!edits.ok) return lspErrorResponse(id, -32603, edits.error);
	let result = source;
	for (let i = edits.value.length - 1; i >= 0; i -= 1) {
		const e = edits.value[i];
		result = result.byteSlice(0, e.start) + e.newText + result.byteSlice(e.end, result.byteLength);
	}
	const kept = checkLossless(source, result);
	if (!kept.ok) return lspErrorResponse(id, -32603, "fmt refused: " + kept.error);
	const items = textEditsJson(source, edits.value, 0);
	if (!items.ok) return lspErrorResponse(id, -32603, items.error);
	return lspResponse(id, "[" + items.value + "]");
}

interface LspOnTypeFormattingParams {
	textDocument: LspTextDocumentIdentifier;
	position: LspPosition;
	ch: string;
}

export function handleOnTypeFormatting(id: string, params: JsonValue, db: TransAmDb): string {
	const decoded = lspDecodeParams<LspOnTypeFormattingParams>(params);
	if (!decoded.ok) return lspInvalidParams(id, "textDocument/onTypeFormatting", decoded.error);
	const position = lspCheckPosition(decoded.value.position, "position");
	if (!position.ok) return lspInvalidParams(id, "textDocument/onTypeFormatting", position.error);
	const uri = decoded.value.textDocument.uri;
	const path = lspUriToPath(uri);
	const source = dbGetSource(db, path);
	if (source == "") return lspResponse(id, "[]");

	const typed = decoded.value.ch;
	if (typed != ";" && typed != "}") return lspResponse(id, "[]");
	const cursor = formattingBytePosition(source, position.value);
	const offset = lineOffset(source, cursor.line) + cursor.column - 1;
	if (offset < 1 || offset > source.byteLength || source.byteSlice(offset - 1, offset) != typed) return lspResponse(id, "[]");

	if (!_fmtParsersRegistered) {
		registerCoreParsers();
		_fmtParsersRegistered = true;
	}
	const parsed = parseSource(source, createDefineTable());
	if (!parsed.ok) return lspResponse(id, "[]");
	const typedAt: FmtPos = { line: cursor.line, column: cursor.column - 1 };
	const run = rangeStatements(parsed.value, typedAt, typedAt);
	if (!run.ok) return lspErrorResponse(id, -32603, run.error);
	if (run.value == null) return lspResponse(id, "[]");
	const end = run.value.last.location;
	if (end.endLine != cursor.line || end.endColumn != cursor.column) return lspResponse(id, "[]");
	return formatRunResponse(id, source, db, path, run.value);
}

function formattingDb(source: string): TransAmDb {
	const db = createTransAmDb();
	dbSetFileText(db, lspUriToPath("file:///fmt/probe.ms"), source);
	return db;
}

const FORMAT_PARAMS = "{\"textDocument\":{\"uri\":\"file:///fmt/probe.ms\"}}";
const RANGE_PARAMS = "{\"textDocument\":{\"uri\":\"file:///fmt/probe.ms\"},\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":1,\"character\":5}}}";
const LOSSY = "const x = a // why a\n\t+ b;\n";

test "document formatting refuses an edit that changes a token" {
	assert handleFormatting("1", lspJsonOf(FORMAT_PARAMS), formattingDb(LOSSY)).contains("fmt refused");
}

test "range formatting refuses an edit that changes a token" {
	assert handleRangeFormatting("1", lspJsonOf(RANGE_PARAMS), formattingDb(LOSSY)).contains("fmt refused");
}

test "document formatting still edits a lossless source" {
	assert handleFormatting("1", lspJsonOf(FORMAT_PARAMS), formattingDb("const  a=1;\n")).contains("newText");
}

function formattingItems(response: string): JsonValue[] {
	const message = lspJsonOf(response);
	if (message.id.asInt32(-1) != 1 || message.result.kind != JsonKind.Array) throw new Error("Expected formatting result: " + response);
	return lspJsonItems(message.result);
}

function quickfixItemsAt(source: string, line: int32): JsonValue[] {
	const params = "{\"textDocument\":{\"uri\":\"file:///fmt/probe.ms\"},\"range\":{\"start\":{\"line\":" + line.toString() + ",\"character\":0},\"end\":{\"line\":" + line.toString() + ",\"character\":1}}}";
	return formattingItems(handleCodeAction("1", lspJsonOf(params), formattingDb(source)));
}

function quickfixItems(source: string): JsonValue[] {
	return quickfixItemsAt(source, 1);
}

function quickfixEdit(action: JsonValue): JsonValue {
	const changes = action.edit.changes;
	const edits = lspJsonItems(changes.getDynamicField("file:///fmt/probe.ms"));
	if (edits.length != 1) throw new Error("Expected one quickfix edit: " + stringify(action));
	return edits[0];
}

test "indent quickfix refuses an edit that drops an adjacent statement" {
	const source = "export function f(): int32 {\n \tconst x = 1; const y = 2;\n\treturn x + y;\n}\n";
	assert quickfixItems(source).length == 0;
}

test "trailing-space quickfix refuses an edit that drops an adjacent statement" {
	const source = "export function f(): int32 {\n    const x = 1; const y = 2;   \n\treturn x + y;\n}\n";
	assert quickfixItems(source).length == 0;
}

test "safe quickfix edits preserve surrounding text and still parse and check" {
	const prefix = "export function f(): int32 {\n";
	const suffix = "\n\treturn x;\n}\n";
	for (const line of [" \tconst x = 1;", "    const x = 1;   "]) {
		const source = prefix + line + suffix;
		const actions = quickfixItems(source);
		assert actions.length == 1;
		const result = applyClientUtf16Edit(source, quickfixEdit(actions[0]));
		assert result != source;
		assert result.startsWith(prefix);
		assert result.endsWith(suffix);
		assert checkLossless(source, result).ok;
		assert parseSource(result, createDefineTable()).ok;
		assert dbTypeCheck(formattingDb(result), "/fmt/probe.ms").errors.length == 0;
	}
}

function clientUtf16Offset(source: string, line: int32, character: int32): int32 {
	const lines = splitLines(source);
	if (line < 0 || line >= lines.length || character < 0) throw new Error("Invalid client position");
	const length = lines[line].length;
	const start = LineIndex.buildLsp(source).lineStart(line + 1);
	return source.byteSlice(0, start).length + (character > length ? length : character);
}

function applyClientUtf16Edit(source: string, edit: JsonValue): string {
	const range = edit.range;
	const start = range.start;
	const end = range.end;
	const from = clientUtf16Offset(source, start.line.asInt32(-1) as int32, start.character.asInt32(-1) as int32);
	const to = clientUtf16Offset(source, end.line.asInt32(-1) as int32, end.character.asInt32(-1) as int32);
	if (to < from) throw new Error("Reversed client edit: " + stringify(edit));
	return source.slice(0, from) + edit.newText.asString() + source.slice(to, source.length);
}

function editCharacter(edit: JsonValue, side: string, field: string): int32 {
	return edit.range.getDynamicField(side).getDynamicField(field).asInt32(-1) as int32;
}

function assertEditsWithin(edits: JsonValue[], line: int32, from: int32, to: int32): void {
	if (edits.length == 0) throw new Error("Expected at least one edit");
	for (const edit of edits) {
		const inside = editCharacter(edit, "start", "line") == line && editCharacter(edit, "end", "line") == line;
		if (!inside || editCharacter(edit, "start", "character") < from || editCharacter(edit, "end", "character") > to) throw new Error("Edit leaves the formatted span: " + stringify(edit));
	}
}

function assertDocumentUtf16(text: string, endCharacter: int32): void {
	const source = "export const s=\"" + text + "\";";
	const edits = formattingItems(handleFormatting("1", lspJsonOf(FORMAT_PARAMS), formattingDb(source)));
	const last = edits[edits.length - 1];
	if (editCharacter(last, "end", "line") != 0 || editCharacter(last, "end", "character") != endCharacter) throw new Error("Wrong document UTF-16 end: " + stringify(last));
	const result = applyClientUtf16Edits(source, edits);
	if (result != "export const s = \"" + text + "\";\n") throw new Error("Wrong formatted document: " + result);
	if (!parseSource(result, createDefineTable()).ok || dbTypeCheck(formattingDb(result), "/fmt/probe.ms").errors.length != 0) throw new Error("Formatted document must parse and check");
}

function assertRangeUtf16(text: string, startCharacter: int32, endCharacter: int32): void {
	const prefix = "export const s=\"" + text + "\"; ";
	const source = prefix + "export const   n=2;";
	const character = startCharacter + 1;
	const params = `{"textDocument":{"uri":"file:///fmt/probe.ms"},"range":{"start":{"line":0,"character":${character}},"end":{"line":0,"character":${character}}}}`;
	const edits = formattingItems(handleRangeFormatting("1", lspJsonOf(params), formattingDb(source)));
	assertEditsWithin(edits, 0, startCharacter, endCharacter);
	const result = applyClientUtf16Edits(source, edits);
	if (result != prefix + "export const n = 2;") throw new Error("Range edit changed surrounding text: " + result);
	if (!checkLossless(source, result).ok || !parseSource(result, createDefineTable()).ok || dbTypeCheck(formattingDb(result), "/fmt/probe.ms").errors.length != 0) throw new Error("Range edit must preserve tokens, parse and check");
}

test "formatting position clamps inside an astral pair to its start" {
	assert formattingBytePosition("é😀z", { line: 0, character: 1 }).column == 3;
	assert formattingBytePosition("é😀z", { line: 0, character: 2 }).column == 3;
	assert formattingBytePosition("é😀z", { line: 0, character: 3 }).column == 7;
}

test "range formatting reports invalid position parameters" {
	const db = formattingDb("export const x=1;");
	for (const position of ["{\"line\":0,\"character\":-1}", "{\"line\":-1,\"character\":0}", "{}"]) {
		const params = `{"textDocument":{"uri":"file:///fmt/probe.ms"},"range":{"start":${position},"end":${position}}}`;
		const response = handleRangeFormatting("1", lspJsonOf(params), db);
		assert parseJson(response).ok;
		assert lspJsonOf(response).id.asInt32(-1) == 1;
		assert lspJsonOf(response).error.code.asInt32(-1) == -32602;
	}
}

test "formatting client fixture slices count UTF-16 units" {
	const text = "é😀日";
	assert text.length == 4;
	assert text.byteLength == 9;
	assert text.slice(0, 1) == "é";
	assert text.slice(0, 3) == "é😀";
	assert text.byteSlice(0, 6).length == 3;
}

test "document formatting ASCII coordinate control" {
	assertDocumentUtf16("x", 19);
}

test "document formatting ends at BMP UTF-16 position" {
	assertDocumentUtf16("ééé", 21);
}

test "document formatting ends at astral UTF-16 position" {
	assertDocumentUtf16("😀😀😀", 24);
}

test "range formatting ASCII coordinate control" {
	assertRangeUtf16("x", 20, 39);
}

test "range formatting selects and edits after BMP text" {
	assertRangeUtf16("ééé", 22, 41);
}

test "range formatting selects and edits after astral text" {
	assertRangeUtf16("😀😀😀", 25, 44);
}

function assertFormattedBuffer(source: string, result: string): void {
	if (!checkLossless(source, result).ok || !parseSource(result, createDefineTable()).ok || dbTypeCheck(formattingDb(result), "/fmt/probe.ms").errors.length != 0) throw new Error("Applied edit must preserve tokens, parse and check");
}

function assertMultilineDocument(eol: string): void {
	const source = "export const first=\"é😀\";" + eol + "export const last=\"日😀\";";
	const edits = formattingItems(handleFormatting("1", lspJsonOf(FORMAT_PARAMS), formattingDb(source)));
	const last = edits[edits.length - 1];
	if (editCharacter(last, "end", "line") != 1 || editCharacter(last, "end", "character") != 24) throw new Error("Wrong multiline document end: " + stringify(last));
	const result = applyClientUtf16Edits(source, edits);
	if (!result.contains("export const first = \"é😀\";") || !result.contains("export const last = \"日😀\";")) throw new Error("Missing formatted declarations");
	assertFormattedBuffer(source, result);
	if (formattingItems(handleFormatting("1", lspJsonOf(FORMAT_PARAMS), formattingDb(result))).length != 0) throw new Error("Document formatting is not idempotent");
}

function assertMultilineRange(eol: string): void {
	const prefix = "export const first=\"é😀\";" + eol + "export const second=\"😀\"; ";
	const suffix = eol + "export const last=\"日\";" + eol;
	const source = prefix + "export const   n=2;" + suffix;
	const params = "{\"textDocument\":{\"uri\":\"file:///fmt/probe.ms\"},\"range\":{\"start\":{\"line\":1,\"character\":27},\"end\":{\"line\":1,\"character\":27}}}";
	const edits = formattingItems(handleRangeFormatting("1", lspJsonOf(params), formattingDb(source)));
	assertEditsWithin(edits, 1, 26, 45);
	const result = applyClientUtf16Edits(source, edits);
	if (result != prefix + "export const n = 2;" + suffix) throw new Error("Multiline range edit changed surrounding text");
	assertFormattedBuffer(source, result);
	if (formattingItems(handleRangeFormatting("1", lspJsonOf(params), formattingDb(result))).length != 0) throw new Error("Range formatting is not idempotent");
}

function assertUnicodeQuickfix(eol: string, line: string, endCharacter: int32): void {
	const prefix = "export function f(): string {" + eol;
	const suffix = eol + "\treturn x;" + eol + "}" + eol;
	const source = prefix + line + suffix;
	const actions = quickfixItems(source);
	if (actions.length != 1) throw new Error("Expected Unicode quickfix");
	const edit = quickfixEdit(actions[0]);
	const range = edit.range;
	const start = range.start;
	const end = range.end;
	if (start.line.asInt32(-1) != 1 || start.character.asInt32(-1) != 0 || end.line.asInt32(-1) != 1 || end.character.asInt32(-1) != endCharacter) throw new Error("Quickfix range must exclude the line ending: " + stringify(edit));
	const result = applyClientUtf16Edit(source, edit);
	if (!result.startsWith(prefix) || !result.endsWith(suffix) || edit.newText.asString().trim() != "const x = \"é😀\";") throw new Error("Quickfix changed surrounding text");
	assertFormattedBuffer(source, result);
	if (quickfixItems(result).length != 0) throw new Error("Quickfix is not idempotent");
}

test "client offsets count UTF-16 across LF and CRLF" {
	assert clientUtf16Offset("é😀\n日", 1, 1) == 5;
	assert clientUtf16Offset("é😀\r\n日", 1, 1) == 6;
	assert clientUtf16Offset("é😀\r\n日", 0, 100) == 3;
}

test "document edits apply and stabilize across Unicode LF lines" {
	assertMultilineDocument("\n");
}

test "document edits apply and stabilize across Unicode CRLF lines" {
	assertMultilineDocument("\r\n");
}

test "range edits preserve Unicode LF lines outside the statement" {
	assertMultilineRange("\n");
}

test "range edits preserve Unicode CRLF lines outside the statement" {
	assertMultilineRange("\r\n");
}

test "mixed-indent Unicode quickfix preserves LF surroundings" {
	assertUnicodeQuickfix("\n", " \tconst x = \"é😀\";", 18);
}

test "mixed-indent Unicode quickfix preserves CRLF surroundings" {
	assertUnicodeQuickfix("\r\n", " \tconst x = \"é😀\";", 18);
}

test "trailing-space Unicode quickfix preserves LF surroundings" {
	assertUnicodeQuickfix("\n", "const x = \"é😀\";   ", 19);
}

test "trailing-space Unicode quickfix preserves CRLF surroundings" {
	assertUnicodeQuickfix("\r\n", "const x = \"é😀\";   ", 19);
}

function quickfixText(source: string): string {
	const actions = quickfixItems(source);
	if (actions.length != 1) throw new Error("Expected one quickfix, got " + actions.length.toString());
	return quickfixEdit(actions[0]).newText.asString();
}

test "indent quickfix spells each literal as the document format does" {
	const prefix = "export function f(): string {\n";
	const suffix = "\n\treturn x;\n}\n";
	for (const [written, printed] of [["'a'", "\"a\""], ["\"a\\u0041\"", "\"a\\u0041\""], ["`a${1}`", "`a${1}`"]]) {
		const source = prefix + " \tconst x = " + written + ";" + suffix;
		const result = prefix + "\tconst x = " + printed + ";" + suffix;
		assert quickfixText(source) == "\tconst x = " + printed + ";";
		assertFormattedBuffer(source, result);
	}
}

test "indent quickfix takes its line from the edits when an earlier line splits in two" {
	const source = "const a = 1; const b = 2;\nfunction f(): int32 {\n \tconst x = 1;\n\treturn x;\n}\n";
	const actions = quickfixItemsAt(source, 2);
	assert actions.length == 1;
	assert quickfixEdit(actions[0]).newText.asString() == "\tconst x = 1;";
}

test "quickfix cache follows the format options of the same source" {
	const source = "function f(): int32 {\n\tconst x = 1;   \n\treturn x;\n}\n";
	const options = getFormatOptions(formattingDb(source), lspUriToPath("file:///fmt/probe.ms"));
	const was = options.useTabs;
	assert quickfixText(source) == "\tconst x = 1;";
	options.useTabs = false;
	const spaced = quickfixText(source);
	options.useTabs = was;
	assert spaced == "  const x = 1;";
}

test "indent quickfix reads its own buffer after another document was formatted" {
	const source = "export function f(): string {\n \tconst x = \"a\";\n\treturn x;\n}\n";
	handleFormatting("1", lspJsonOf(FORMAT_PARAMS), formattingDb("export const a = 1;\nconst x12 = 'zzzz';\n"));
	assert quickfixText(source) == "\tconst x = \"a\";";
}

function applyClientUtf16Edits(source: string, edits: JsonValue[]): string {
	let result = source;
	for (let i = edits.length - 1; i >= 0; i -= 1) result = applyClientUtf16Edit(result, edits[i]);
	return result;
}

function assertOneLineChange(eol: string, value: string): void {
	const head = "export const a = \"é😀\";" + eol;
	const tail = "export const last = 3;" + eol;
	const source = head + "export const   b = " + value + ";" + eol + tail;
	const edits = formattingItems(handleFormatting("1", lspJsonOf(FORMAT_PARAMS), formattingDb(source)));
	assertEditsWithin(edits, 1, 0, 1000);
	if (applyClientUtf16Edits(source, edits) != head + "export const b = " + value + ";" + eol + tail) throw new Error("Edits do not reproduce the formatted text");
}

test "document formatting edits only the line that changes" {
	assertOneLineChange("\n", "2");
}

test "document formatting edits only the changed line holding non-ASCII text" {
	assertOneLineChange("\n", "\"é😀\"");
}

test "document formatting turns CRLF into LF with one edit per line break and one edit for the changed line" {
	const source = "export const a = \"é😀\";\r\nexport const   b = \"日😀\";\r\nexport const last = 3;\r\n";
	const edits = formattingItems(handleFormatting("1", lspJsonOf(FORMAT_PARAMS), formattingDb(source)));
	if (applyClientUtf16Edits(source, edits) != "export const a = \"é😀\";\nexport const b = \"日😀\";\nexport const last = 3;\n") throw new Error("Edits do not reproduce the formatted text");
	let inline = 0;
	for (const edit of edits) {
		if (edit.newText.asString() != "\n") {
			assertEditsWithin([edit], 1, 0, 1000);
			inline += 1;
		}
	}
	assert inline == 1;
	assert edits.length == 4;
}

test "document formatting projects all compiler terminators to client edits after an astral literal" {
	for (const separator of ["\n", "\r\n", "\r", "\u2028", "\u2029"]) {
		const source = "export const icon = \"😀\";" + separator + "export const   value=icon;\n";
		const edits = formattingItems(handleFormatting("1", lspJsonOf(FORMAT_PARAMS), formattingDb(source)));
		assert applyClientUtf16Edits(source, edits) == "export const icon = \"😀\";\nexport const value = icon;\n";
	}
}

function rangeFormatted(source: string, startLine: int32, startCharacter: int32, endLine: int32, endCharacter: int32): string {
	const params = `{"textDocument":{"uri":"file:///fmt/probe.ms"},"range":{"start":{"line":${startLine},"character":${startCharacter}},"end":{"line":${endLine},"character":${endCharacter}}}}`;
	const result = applyClientUtf16Edits(source, formattingItems(handleRangeFormatting("1", lspJsonOf(params), formattingDb(source))));
	assertFormattedBuffer(source, result);
	return result;
}

const TWO_LOOSE = "export function f(): int32 {\n\tconst  x=1;\n\tconst   y=2;\n\treturn x+y;\n}\n";
const TWO_TIDY = "export function f(): int32 {\n\tconst x = 1;\n\tconst y = 2;\n\treturn x+y;\n}\n";

test "range formatting projects a client line containing a Unicode separator into compiler lines" {
	for (const separator of ["\n", "\r\n", "\r", "\u2028", "\u2029"]) {
		const prefix = "export const icon = \"😀\";";
		const statement = "export const   value=icon;";
		const source = prefix + separator + statement + "\n";
		const unicode = separator == "\u2028" || separator == "\u2029";
		const line = unicode ? 0 : 1;
		const character = unicode ? prefix.length + separator.length : 0;
		assert rangeFormatted(source, line, character, line, character + statement.length) == prefix + separator + "export const value = icon;\n";
	}
}

test "range over two statements formats both and leaves the third alone" {
	assert rangeFormatted(TWO_LOOSE, 1, 0, 2, 14) == TWO_TIDY;
}

test "range starting mid-statement and ending in the next one formats both statements" {
	assert rangeFormatted(TWO_LOOSE, 1, 9, 2, 8) == TWO_TIDY;
}

test "range over statements in a nested block formats the run inside the block" {
	const source = "export function f(c: boolean): int32 {\n\tlet z=0;\n\tif (c) {\n\t\tconst  x=1;\n\t\tconst   y=2;\n\t\tz=x+y;\n\t}\n\treturn z;\n}\n";
	const expected = "export function f(c: boolean): int32 {\n\tlet z=0;\n\tif (c) {\n\t\tconst x = 1;\n\t\tconst y = 2;\n\t\tz=x+y;\n\t}\n\treturn z;\n}\n";
	assert rangeFormatted(source, 3, 2, 4, 5) == expected;
}

test "range over a statement and one in an outer block formats the enclosing statements" {
	const source = "export function f(c: boolean): int32 {\n\tlet  z=0;\n\tif (c) {\n\t\tz=1;\n\t}\n\treturn  z;\n}\n";
	const expected = "export function f(c: boolean): int32 {\n\tlet z = 0;\n\tif (c) {\n\t\tz = 1;\n\t}\n\treturn z;\n}\n";
	assert rangeFormatted(source, 1, 0, 5, 5) == expected;
}

test "range formatting keeps one blank line between covered statements and squeezes more" {
	const source = "const  a=1;\n\n\n\nconst   b=2;\nconst c = 3;\n";
	assert rangeFormatted(source, 0, 0, 4, 3) == "const a = 1;\n\nconst b = 2;\nconst c = 3;\n";
}

test "range formatting keeps one blank line between covered statements of a block, as the document does" {
	const source = "export function f(): int32 {\n\tconst  x=1;\n\n\n\tconst   y=2;\n\treturn x+y;\n}\n";
	assert rangeFormatted(source, 1, 0, 4, 14) == "export function f(): int32 {\n\tconst x = 1;\n\n\tconst y = 2;\n\treturn x+y;\n}\n";
}

test "range over two class members formats the whole class declaration" {
	const source = "export class C {\n\tx:   int32=1;\n\ty:   int32=2;\n\tz:   int32=3;\n}\n";
	const expected = "export class C {\n\tx: int32 = 1;\n\ty: int32 = 2;\n\tz: int32 = 3;\n}\n";
	assert rangeFormatted(source, 1, 0, 2, 5) == expected;
}

test "range formatting over a run is idempotent" {
	const once = rangeFormatted(TWO_LOOSE, 1, 0, 2, 14);
	assert rangeFormatted(once, 1, 0, 2, 14) == once;
}

function onTypeFormatted(source: string, line: int32, character: int32, ch: string): string {
	const params = `{"textDocument":{"uri":"file:///fmt/probe.ms"},"position":{"line":${line},"character":${character}},"ch":"${ch}","options":{"tabSize":2,"insertSpaces":true}}`;
	const result = applyClientUtf16Edits(source, formattingItems(handleOnTypeFormatting("1", lspJsonOf(params), formattingDb(source))));
	assertFormattedBuffer(source, result);
	return result;
}

test "semicolon formats the statement it ends and leaves its neighbours alone" {
	assert onTypeFormatted(TWO_LOOSE, 1, 12, ";") == "export function f(): int32 {\n\tconst x = 1;\n\tconst   y=2;\n\treturn x+y;\n}\n";
}

test "semicolon formats the statement one block deeper and after a non-ASCII line" {
	const source = "const s = \"h\u{e9}llo \u{1F600}\";\nexport function f(c: boolean): int32 {\n\tif (c) {\n\t\tconst  x=1;\n\t\tconst   y=2;\n\t}\n\treturn 0;\n}\n";
	const expected = "const s = \"h\u{e9}llo \u{1F600}\";\nexport function f(c: boolean): int32 {\n\tif (c) {\n\t\tconst x = 1;\n\t\tconst   y=2;\n\t}\n\treturn 0;\n}\n";
	assert onTypeFormatted(source, 3, 13, ";") == expected;
}

test "closing brace formats the block it closes" {
	const source = "export function f(c: boolean): int32 {\n\tlet  z=0;\n\tif (c) {\n\t\tz=1;\n\t}\n\treturn  z;\n}\n";
	assert onTypeFormatted(source, 4, 2, "}") == "export function f(c: boolean): int32 {\n\tlet  z=0;\n\tif (c) {\n\t\tz = 1;\n\t}\n\treturn  z;\n}\n";
}

test "on-type formatting answers no edit when the source does not parse" {
	const params = "{\"textDocument\":{\"uri\":\"file:///fmt/probe.ms\"},\"position\":{\"line\":0,\"character\":10},\"ch\":\";\"}";
	assert formattingItems(handleOnTypeFormatting("1", lspJsonOf(params), formattingDb("const  x=;\nconst   y=2;\n"))).length == 0;
}

test "on-type formatting answers no edit when the typed character is not at the cursor" {
	assert onTypeFormatted(TWO_LOOSE, 1, 11, ";") == TWO_LOOSE;
	assert onTypeFormatted(TWO_LOOSE, 1, 12, "}") == TWO_LOOSE;
}
