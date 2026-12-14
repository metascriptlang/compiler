// Literal Printers — number, string, boolean, identifier

import { Node, SourceLocation, NumberLiteralData, StringLiteralData, UnreachableStmtData, BooleanLiteralData, IdentifierData, BigIntLiteralData, RegexLiteralData } from "../../../ast/node";
import { FormatOptions } from "../options";
import { Doc, docText } from "../doc";
import { LineIndex, lineStart } from "../../../utils/sourceLines";
import { isDigit } from "../../../lexer/chars";

export function printNullLiteral(node: Node, options: FormatOptions): Doc {
	const pos = sourceOffset(options.source, node.location.line, node.location.column - 1);
	const word = "undefined";
	if (pos >= 0 && options.source.byteSlice(pos, pos + word.byteLength) == word) return docText(word);
	return docText("null");
}

export function printNumberLiteral(node: Node, options: FormatOptions): Doc {
	const d = node.data as NumberLiteralData;
	const raw = rawNumberAt(node, options.source);
	return docText(raw != "" ? raw : d.value.toString());
}

function rawNumberAt(node: Node, source: string): string {
	const start = sourceOffset(source, node.location.line, node.location.column - 1);
	if (start < 0 || !isDigit(source.byteAt(start))) return "";
	const hex = source.byteAt(start) == "0".code && start + 1 < source.byteLength
		&& (source.byteAt(start + 1) == "x".code || source.byteAt(start + 1) == "X".code);
	let end = start;
	while (end < source.byteLength) {
		const ch = source.byteAt(end);
		const prev = end > start ? source.byteAt(end - 1) : 0;
		const exponentSign = !hex && (ch == "+".code || ch == "-".code) && (prev == "e".code || prev == "E".code);
		const fraction = ch == ".".code && end + 1 < source.byteLength && isDigit(source.byteAt(end + 1));
		if (!(isDigit(ch) || (ch >= "a".code && ch <= "z".code) || (ch >= "A".code && ch <= "Z".code)
			|| ch == "_".code || fraction || exponentSign)) break;
		end = end + 1;
	}
	return source.byteSlice(start, end);
}

// Re-escape string content for emission. The lexer unescapes \n, \t, \r, \\, \", \'.
// We must reverse that to produce valid source.
function escapeString(s: string, quote: number): string {
	let out = "";
	// Plain bytes are copied in runs, not one at a time. Escape-relevant bytes
	// are all ASCII, so runs break on character boundaries and multi-byte
	// UTF-8 sequences are never split.
	let runStart = 0;
	let i = 0;
	while (i < s.byteLength) {
		const ch = s.byteAt(i);
		const isEsc = ch == "\\".code || ch == "\n".code || ch == "\t".code || ch == "\r".code
			|| (ch == "\"".code && quote == "\"".code) || (ch == "'".code && quote == "'".code);
		if (isEsc) {
			if (runStart < i) out = out + s.byteSlice(runStart, i);
			out = out + match (ch) {
				"\\".code => "\\\\",
				"\n".code => "\\n",
				"\t".code => "\\t",
				"\r".code => "\\r",
				"\"".code => "\\\"",
				_ => "\\'",
			};
			runStart = i + 1;
		}
		i = i + 1;
	}
	if (runStart < s.byteLength) out = out + s.byteSlice(runStart, s.byteLength);
	return out;
}

const DOUBLE_QUOTE = "\"".code;
const SINGLE_QUOTE = "'".code;

function normalizeStringContent(content: string, preferred: int32, quotesWillChange: boolean): string {
	const alternate = preferred == DOUBLE_QUOTE ? SINGLE_QUOTE : DOUBLE_QUOTE;
	const end = content.byteLength;
	let out = "";
	let copyStart = 0;
	let i = 0;
	while (i < end) {
		const b = content.byteAt(i);
		if (b == "\\".code) {
			if (i + 1 >= end) break;
			const escaped = content.byteAt(i + 1);
			if (quotesWillChange && escaped == alternate) {
				out = out + content.byteSlice(copyStart, i);
				copyStart = i + 1;
			}
			i += 2;
			continue;
		}
		if (b == preferred) {
			out = out + content.byteSlice(copyStart, i) + "\\";
			copyStart = i;
		}
		i += 1;
	}
	if (copyStart == 0 && out == "") return content;
	return out + content.byteSlice(copyStart, end);
}

function stringContent(raw: string): string {
	if (raw.byteLength < 2) throw new Error("internal: a string token is shorter than its quotes: " + raw);
	const first = raw.byteAt(0);
	if ((first != DOUBLE_QUOTE && first != SINGLE_QUOTE) || raw.byteAt(raw.byteLength - 1) != first) {
		throw new Error("internal: a string token without matching quotes: " + raw);
	}
	return raw.byteSlice(1, raw.byteLength - 1);
}

export function normalizeStringToken(raw: string, singleQuote: boolean): string {
	const content = stringContent(raw);
	const chosen = singleQuote ? SINGLE_QUOTE : DOUBLE_QUOTE;
	const alternate = singleQuote ? DOUBLE_QUOTE : SINGLE_QUOTE;
	let chosenCount = 0;
	let alternateCount = 0;
	for (let i = 0; i < content.byteLength; i += 1) {
		const b = content.byteAt(i);
		if (b == chosen) chosenCount += 1;
		else if (b == alternate) alternateCount += 1;
	}
	const quote = chosenCount > alternateCount ? alternate : chosen;
	const normalized = normalizeStringContent(content, quote, raw.byteAt(0) != quote);
	if (normalized == content && raw.byteAt(0) == quote) return raw;
	const mark = quote == DOUBLE_QUOTE ? "\"" : "'";
	return mark + normalized + mark;
}

function isAsciiIdentifier(s: string): boolean {
	if (s.byteLength == 0 || isDigit(s.byteAt(0))) return false;
	for (let i = 0; i < s.byteLength; i += 1) {
		const b = s.byteAt(i);
		const word = (b >= "a".code && b <= "z".code) || (b >= "A".code && b <= "Z".code) || isDigit(b) || b == "_".code || b == "$".code;
		if (!word) return false;
	}
	return true;
}

function normalizeKeyToken(raw: string, singleQuote: boolean): string {
	const content = stringContent(raw);
	if (content != "new" && isAsciiIdentifier(content)) return content;
	return normalizeStringToken(raw, singleQuote);
}

// Extract the raw string token from source text using node position.
// Returns the full token including quotes (e.g., `"hello \"world\""`), or "" if unavailable.
//
// Defensive: bails out for synthetic StringLiteral nodes whose position
// points INSIDE a backtick template literal — there, an embedded `'` or
// `"` is part of the content, not a token delimiter, and a naive scan
// would scoop up the rest of the source. Heuristic: a real string-token
// boundary is preceded by whitespace, punctuation, or start-of-file.
// If the preceding character is `}` (close of `${...}` interpolation) or
// `\`` itself, we're inside a template.
function extractRawStringToken(source: string, line: int32, col: int32): string {
	return extractRawStringTokenAt(source, sourceOffset(source, line, col));
}

export function extractRawStringTokenAt(source: string, pos: int32): string {
	if (pos < 0 || pos >= source.byteLength) return "";
	// Expect a quote character at this position
	const quote = source.byteAt(pos);
	if (quote != "\"".code && quote != "'".code) return "";
	// Reject if the preceding char would mean we're inside a template
	// literal (between text/interpolation pieces in `\`...${x}'...\``).
	if (pos > 0) {
		const prev = source.byteAt(pos - 1);
		if (prev == "}".code || prev == "`".code) return "";
	}
	// Scan forward to find the matching closing quote (respecting escapes)
	let end = pos + 1;
	while (end < source.byteLength) {
		const ch = source.byteAt(end);
		if (ch == "\\".code) { end = end + 2; continue; } // skip escaped char
		if (ch == quote) { end = end + 1; break; }
		end = end + 1;
	}
	return source.byteSlice(pos, end);
}

let lines = LineIndex.build("");
let indexed = "";

export function indexSourceLines(source: string): void {
	lines = LineIndex.build(source);
	indexed = source;
}

export function sourceOffset(source: string, line: int32, col: int32): int32 {
	if (source == "" || line < 1 || line > lines.starts.length) return -1;
	const pos = lines.lineStart(line) + col;
	return pos < source.byteLength ? pos : -1;
}

export function sourceSpan(source: string, line: int32, column: int32, endLine: int32, endColumn: int32): string {
	const start = sourceOffset(source, line, column - 1);
	let end = sourceOffset(source, endLine, endColumn - 1);
	if (end < 0) end = source.byteLength;
	return start < 0 || end < start ? "" : source.byteSlice(start, end);
}

export function blankLineBefore(line: int32): boolean {
	if (line < 2) return false;
	const from = lines.lineStart(line - 1);
	const to = lines.lineStart(line);
	if (to == from) return false;
	for (let i = from; i < to; i += 1) {
		const ch = indexed.byteAt(i);
		if (ch != " ".code && ch != "\t".code && ch != "\r".code && ch != "\n".code) return false;
	}
	return true;
}

export function sourceByteAt(source: string, line: int32, column: int32): int32 {
	const pos = sourceOffset(source, line, column - 1);
	return pos >= 0 ? source.byteAt(pos) : -1;
}

function skipQuoted(source: string, pos: int32): int32 {
	const quote = source.byteAt(pos);
	let end = pos + 1;
	while (end < source.byteLength) {
		const ch = source.byteAt(end);
		if (ch == "\\".code) { end = end + 2; continue; }
		end = end + 1;
		if (ch == quote) break;
	}
	return end;
}

function skipInterpolation(source: string, pos: int32): int32 {
	let depth = 1;
	let end = pos;
	while (end < source.byteLength) {
		const ch = source.byteAt(end);
		if (ch == "\"".code || ch == "'".code) { end = skipQuoted(source, end); continue; }
		if (ch == "`".code) { end = skipTemplate(source, end); continue; }
		if (ch == "{".code) depth = depth + 1;
		if (ch == "}".code) {
			depth = depth - 1;
			if (depth == 0) return end + 1;
		}
		end = end + 1;
	}
	return end;
}

function skipTemplate(source: string, pos: int32): int32 {
	let end = pos + 1;
	while (end < source.byteLength) {
		const ch = source.byteAt(end);
		if (ch == "\\".code) { end = end + 2; continue; }
		if (ch == "`".code) return end + 1;
		if (ch == "$".code && end + 1 < source.byteLength && source.byteAt(end + 1) == "{".code) {
			end = skipInterpolation(source, end + 2);
			continue;
		}
		end = end + 1;
	}
	return end;
}

export function skipBlanks(source: string, from: int32): int32 {
	let pos = from;
	while (pos < source.byteLength && (source.byteAt(pos) == " ".code || source.byteAt(pos) == "\t".code)) pos = pos + 1;
	return pos;
}

export function writtenInitializer(source: string, line: int32, column: int32, name: string): string {
	const start = sourceOffset(source, line, column - 1);
	if (start < 0) return "";
	const eq = skipBlanks(source, start + name.byteLength);
	if (eq >= source.byteLength || source.byteAt(eq) != "=".code) return "";
	let end = eq + 1;
	let depth = 0;
	while (end < source.byteLength) {
		const ch = source.byteAt(end);
		if (ch == "\"".code || ch == "'".code) { end = skipQuoted(source, end); continue; }
		if (ch == "`".code) { end = skipTemplate(source, end); continue; }
		if (ch == "/".code && end + 1 < source.byteLength && (source.byteAt(end + 1) == "/".code || source.byteAt(end + 1) == "*".code)) break;
		if (ch == "(".code || ch == "[".code || ch == "{".code) depth = depth + 1;
		if (ch == ")".code || ch == "]".code || ch == "}".code) {
			if (depth == 0) break;
			depth = depth - 1;
		}
		if (depth == 0 && (ch == ",".code || ch == "\n".code || ch == "\r".code)) break;
		end = end + 1;
	}
	return source.byteSlice(eq + 1, end).trim();
}

export function rawBalancedAt(source: string, line: int32, column: int32): string {
	const open = sourceOffset(source, line, column - 1);
	if (open < 0) return "";
	const first = source.byteAt(open);
	if (first != "{".code && first != "[".code) return "";
	let depth = 0;
	let end = open;
	while (end < source.byteLength) {
		const ch = source.byteAt(end);
		if (ch == "\"".code || ch == "'".code) { end = skipQuoted(source, end); continue; }
		if (ch == "`".code) { end = skipTemplate(source, end); continue; }
		if (ch == "{".code || ch == "[".code || ch == "(".code) depth = depth + 1;
		if (ch == "}".code || ch == "]".code || ch == ")".code) {
			depth = depth - 1;
			if (depth == 0) return source.byteSlice(open, end + 1);
		}
		end = end + 1;
	}
	return "";
}

export function rawGenericsAt(source: string, line: int32, column: int32, name: string): string {
	const start = sourceOffset(source, line, column - 1);
	if (start < 0) return "";
	return rawGenericsFrom(source, start, name);
}

export function rawGenericsFrom(source: string, start: int32, name: string): string {
	const open = skipBlanks(source, start + name.byteLength);
	if (open >= source.byteLength || source.byteAt(open) != "<".code) return "";
	let depth = 0;
	let end = open;
	while (end < source.byteLength) {
		const ch = source.byteAt(end);
		if (ch == "\"".code || ch == "'".code) { end = skipQuoted(source, end); continue; }
		if (ch == "<".code) depth = depth + 1;
		if (ch == ">".code && !(end > 0 && source.byteAt(end - 1) == "=".code)) {
			depth = depth - 1;
			if (depth == 0) return source.byteSlice(open, end + 1);
		}
		end = end + 1;
	}
	return "";
}

export function unoptionalized(type: string): string {
	const suffix = ") | null";
	if (type.startsWith("(") && type.endsWith(suffix)) return type.byteSlice(1, type.byteLength - suffix.byteLength);
	return type;
}

function writtenNameEnd(source: string, start: int32, name: string): int32 {
	const ch = source.byteAt(start);
	return ch == "\"".code || ch == "'".code ? skipQuoted(source, start) : start + name.byteLength;
}

export function writtenSymbolKey(source: string, line: int32, column: int32, name: string): string {
	if (sourceByteAt(source, line, column) != "[".code) return "";
	if (name == "toItems") return "[Symbol.iterator]";
	if (name == "toItemsAsync") return "[Symbol.asyncIterator]";
	throw new Error(`internal: fmt found the member '${name}' written at a '[' that is no iterator symbol key`);
}

// A declared member name as written: a quoted name keeps its quotes unless it is a plain identifier.
export function writtenMemberName(source: string, line: int32, column: int32, name: string, singleQuote: boolean): string {
	const key = rawObjectKeyAt(source, line, column, singleQuote);
	return key == "" ? name : key;
}

export function writtenOptional(source: string, line: int32, column: int32, name: string): boolean {
	const start = sourceOffset(source, line, column - 1);
	if (start < 0) return false;
	const pos = skipBlanks(source, writtenNameEnd(source, start, name));
	return pos < source.byteLength && source.byteAt(pos) == "?".code;
}

export function writtenMethodSignature(source: string, line: int32, column: int32, name: string): boolean {
	const start = sourceOffset(source, line, column - 1);
	if (start < 0) return false;
	let pos = skipBlanks(source, start + name.byteLength);
	if (pos < source.byteLength && source.byteAt(pos) == "?".code) pos = skipBlanks(source, pos + 1);
	return pos < source.byteLength && source.byteAt(pos) == "(".code;
}

export function methodSignatureText(type: string): string {
	let depth = 0;
	for (let i = 0; i < type.byteLength; i += 1) {
		const ch = type.byteAt(i);
		if (ch == "(".code) depth = depth + 1;
		if (ch == ")".code) {
			depth = depth - 1;
			if (depth == 0) {
				if (!type.byteSlice(i + 1, type.byteLength).startsWith(" => ")) return "";
				return type.byteSlice(0, i + 1) + ": " + type.byteSlice(i + 5, type.byteLength);
			}
		}
	}
	return "";
}

export function writtenTypeAfterOptional(source: string, line: int32, column: int32, name: string, type: string): boolean {
	const start = sourceOffset(source, line, column - 1);
	if (start < 0) return false;
	let pos = skipBlanks(source, writtenNameEnd(source, start, name));
	if (pos >= source.byteLength || source.byteAt(pos) != "?".code) return false;
	pos = skipBlanks(source, pos + 1);
	if (pos >= source.byteLength || source.byteAt(pos) != ":".code) return false;
	return writtenSpacingAside(source, pos + 1, type);
}

function isSpacing(ch: int32): boolean {
	return ch == " ".code || ch == "\t".code || ch == "\n".code || ch == "\r".code;
}

function writtenSpacingAside(source: string, from: int32, text: string): boolean {
	let pos = from;
	let i = 0;
	while (i < text.byteLength) {
		if (isSpacing(text.byteAt(i))) {
			i = i + 1;
			continue;
		}
		while (pos < source.byteLength && isSpacing(source.byteAt(pos))) pos = pos + 1;
		if (pos >= source.byteLength || source.byteAt(pos) != text.byteAt(i)) return false;
		pos = pos + 1;
		i = i + 1;
	}
	return true;
}

export function codeByteAfter(line: int32, column: int32): int32 {
	let pos = sourceOffset(indexed, line, column - 1);
	if (pos < 0) return -1;
	while (pos < indexed.byteLength) {
		const ch = indexed.byteAt(pos);
		const next = pos + 1 < indexed.byteLength ? indexed.byteAt(pos + 1) : 0;
		if (ch == " ".code || ch == "\t".code || ch == "\r".code || ch == "\n".code) pos = pos + 1;
		else if (ch == "/".code && next == "/".code) {
			while (pos < indexed.byteLength && indexed.byteAt(pos) != "\n".code) pos = pos + 1;
		} else if (ch == "/".code && next == "*".code) {
			pos = pos + 2;
			while (pos + 1 < indexed.byteLength && !(indexed.byteAt(pos) == "*".code && indexed.byteAt(pos + 1) == "/".code)) pos = pos + 1;
			pos = pos + 2;
		} else return ch;
	}
	return -1;
}

export function isBeforeKeyColon(source: string, key: SourceLocation, line: int32, column: int32): boolean {
	let pos = sourceOffset(source, key.line, key.column - 1);
	const at = sourceOffset(source, line, column - 1);
	if (pos < 0 || at <= pos) return false;
	while (pos < source.byteLength) {
		const ch = source.byteAt(pos);
		const next = pos + 1 < source.byteLength ? source.byteAt(pos + 1) : 0;
		if (ch == ":".code) return pos > at;
		if (ch == "\"".code || ch == "'".code) pos = skipQuoted(source, pos);
		else if (ch == "/".code && next == "/".code) {
			while (pos < source.byteLength && source.byteAt(pos) != "\n".code) pos = pos + 1;
		} else if (ch == "/".code && next == "*".code) {
			pos = pos + 2;
			while (pos + 1 < source.byteLength && !(source.byteAt(pos) == "*".code && source.byteAt(pos + 1) == "/".code)) pos = pos + 1;
			pos = pos + 2;
		} else pos = pos + 1;
	}
	return false;
}

export function rawObjectKeyAt(source: string, line: int32, column: int32, singleQuote: boolean = false): string {
	const pos = sourceOffset(source, line, column - 1);
	if (pos < 0) return "";
	const ch = source.byteAt(pos);
	if (ch == "\"".code || ch == "'".code) return normalizeKeyToken(source.byteSlice(pos, skipQuoted(source, pos)), singleQuote);
	if (ch != "[".code) return "";
	let depth = 0;
	let end = pos;
	while (end < source.byteLength) {
		const c = source.byteAt(end);
		if (c == "\"".code || c == "'".code) { end = skipQuoted(source, end); continue; }
		if (c == "`".code) { end = skipTemplate(source, end); continue; }
		if (c == "[".code) depth = depth + 1;
		if (c == "]".code) {
			depth = depth - 1;
			if (depth == 0) return source.byteSlice(pos, end + 1);
		}
		end = end + 1;
	}
	return "";
}

export function rawTemplateAt(node: Node, options: FormatOptions): string {
	const pos = sourceOffset(options.source, node.location.line, node.location.column - 1);
	if (pos < 0 || options.source.byteAt(pos) != "`".code) return "";
	return options.source.byteSlice(pos, skipTemplate(options.source, pos));
}

export function nativeFrom(nativeName: string): string {
	return " from \"" + escapeString(nativeName, "\"".code) + "\"";
}

export function printStringLiteral(node: Node, options: FormatOptions): Doc {
	const d = node.data as StringLiteralData;
	const template = rawTemplateAt(node, options);
	if (template != "") return docText(template);
	if (options.source != "" && node.location.line > 0) {
		const raw = extractRawStringToken(options.source, node.location.line, node.location.column - 1);
		if (raw != "") return docText(normalizeStringToken(raw, options.singleQuote));
	}
	const q = options.singleQuote ? "'" : "\"";
	return docText(q + escapeString(d.value, q.byteAt(0)) + q);
}

// `unreachable("message")` keeps only the decoded message, so its token is read back from the source after the keyword
// and the parenthesis, as a string literal's is; the message is re-quoted from its value when the source shows no token there.
export function printUnreachableStmt(node: Node, options: FormatOptions): Doc {
	const raw = writtenUnreachableMessage(options.source, node.location);
	if (raw != "") return docText(`unreachable(${normalizeStringToken(raw, options.singleQuote)});`);
	const message = (node.data as UnreachableStmtData).unreachableMsg;
	if (message.length == 0) return docText("unreachable;");
	const q = options.singleQuote ? "'" : "\"";
	return docText(`unreachable(${q}${escapeString(message, q.byteAt(0))}${q});`);
}

function writtenUnreachableMessage(source: string, at: SourceLocation): string {
	const start = sourceOffset(source, at.line, at.column - 1);
	if (start < 0 || source.byteSlice(start, start + 11) != "unreachable") return "";
	const paren = skipBlanks(source, start + 11);
	if (paren >= source.byteLength || source.byteAt(paren) != "(".code) return "";
	return extractRawStringTokenAt(source, skipBlanks(source, paren + 1));
}

export function printBooleanLiteral(node: Node): Doc {
	const d = node.data as BooleanLiteralData;
	if (d.boolValue) return docText("true");
	return docText("false");
}

export function printIdentifier(node: Node): Doc {
	const d = node.data as IdentifierData;
	return docText(d.name);
}

export function printBigIntLiteral(node: Node): Doc {
	const d = node.data as BigIntLiteralData;
	return docText(d.bigintValue);
}

export function printRegexLiteral(node: Node): Doc {
	const d = node.data as RegexLiteralData;
	return docText(d.regexPattern);
}

export function rawThroughBlockAt(source: string, line: int32, column: int32): string {
	const start = sourceOffset(source, line, column - 1);
	if (start < 0) return "";
	let open = start;
	while (open < source.byteLength && source.byteAt(open) != "{".code) open = open + 1;
	if (open >= source.byteLength) return "";
	let depth = 0;
	let end = open;
	while (end < source.byteLength) {
		const ch = source.byteAt(end);
		if (ch == "\"".code || ch == "'".code) { end = skipQuoted(source, end); continue; }
		if (ch == "`".code) { end = skipTemplate(source, end); continue; }
		if (ch == "{".code) depth = depth + 1;
		if (ch == "}".code) {
			depth = depth - 1;
			if (depth == 0) return source.byteSlice(start, end + 1);
		}
		end = end + 1;
	}
	return "";
}
