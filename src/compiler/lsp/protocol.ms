// LSP Protocol — typed params decode, relative import resolution, and the facade the
// handlers import the rest of the wire vocabulary through (jsonEncode, jsonRpc, fileUri).
//
// Pure computation. No I/O — actual stdin/stdout handled by server.ms.

import { parseJson } from "std/serialize/json/parser";
import { JsonKind, JsonValue } from "std/serialize/json/types";
import { jsonValueToStructE } from "std/serialize/json";
import { joinDecodeErrors, asInt32, asString } from "std/serialize/json/accessors";

export { lspJsonString, lspJsonNumber, lspJsonBool } from "./jsonEncode";
export {
	lspParseContentLength, lspFormatMessage, lspIdOf, lspResponse, lspRequest, lspNotification, lspErrorResponse,
} from "./jsonRpc";
export { lspUriToPath, lspPathToUri } from "./fileUri";

export const INVALID_PARAMS: int32 = -32602;

// The params of a message decoded into T: a field T declares that is missing or of another
// kind is an error naming its path, a field T does not declare is skipped.
export function lspDecodeParams<T>(params: JsonValue): Result<T, string> {
	if (params.kind != JsonKind.Object) return Result.err("params must be an object");
	const errs: string[] = [];
	const decoded: T = jsonValueToStructE(params, null as T | null, errs, "");
	return errs.length > 0 ? Result.err(joinDecodeErrors(errs)) : Result.ok(decoded);
}

export function lspJsonOf(text: string): JsonValue {
	const parsed = parseJson(text);
	if (!parsed.ok) throw new Error(`not JSON (${parsed.error}): ${text}`);
	return parsed.value;
}

export function lspJsonItems(v: JsonValue): JsonValue[] {
	return v.kind == JsonKind.Array ? v.items : [];
}

// ===== Path Helpers =====

export { dirname } from "std/fs/path";
import { dirname } from "std/fs/path";

interface DecodeRange { start: DecodePosition; end: DecodePosition; }
interface DecodePosition { line: int32; character: int32; }
interface DecodeRangeParams { textDocument: DecodeDocument; range: DecodeRange; }
interface DecodeDocument { uri: string; }

function decodedRange(text: string): string {
	const r = lspDecodeParams<DecodeRangeParams>(lspJsonOf(text));
	if (!r.ok) return r.error;
	const range = r.value.range;
	return `${r.value.textDocument.uri} ${range.start.line}:${range.start.character}-${range.end.line}:${range.end.character}`;
}

test "params decode by field, whatever their key order, nesting or spacing" {
	const nestedFirst = `{"context":{"diagnostics":[{"range":{"start":{"line":1,"character":2},"end":{"line":1,"character":3}}}]},"range":{"end":{"line":4,"character":5},"start":{"line":0,"character":7}},"textDocument":{"uri":"file:///a.ms"}}`;
	assert decodedRange(nestedFirst) == "file:///a.ms 0:7-4:5";
	assert decodedRange(`{"textDocument" : {"uri" : "file:///b.ms"} , "range" : {"start" : {"line" : 2 , "character" : 3}, "end":{"line":2,"character":4}}}`) == "file:///b.ms 2:3-2:4";
}

test "a missing or mistyped field is an error naming its path" {
	assert decodedRange(`{"textDocument":{"uri":"file:///a.ms"},"context":{"range":{"start":{"line":0,"character":0},"end":{"line":0,"character":0}}}}`).includes("field 'range': expected object, got null");
	assert decodedRange(`{"textDocument":{"uri":7},"range":{"start":{"line":"0","character":0},"end":{"line":1.5,"character":0}}}`)
		== "field 'textDocument.uri': expected string, got int; field 'range.start.line': expected int, got string; field 'range.end.line': expected int, got number";
	assert decodedRange(`[]`) == "params must be an object";
	assert decodedRange(`null`) == "params must be an object";
}

test "response format" {
	const r = lspJsonOf(lspResponse("1", "{\"capabilities\":{}}"));
	assert r.jsonrpc.asString() == "2.0";
	assert r.id.asInt32(-1) == 1;
}

test "notification format" {
	const n = lspJsonOf(lspNotification("textDocument/publishDiagnostics", "{\"uri\":\"file:///a.ms\"}"));
	assert n.method.asString() == "textDocument/publishDiagnostics";
}

test "error response format" {
	const e = lspJsonOf(lspErrorResponse("1", -32601, "Method not found"));
	assert e.id.asInt32(-1) == 1;
	assert e.error.code.asInt32(0) == -32601;
}

test "dirname basic" {
	assert dirname("/a/b/c.ms") == "/a/b";
	assert dirname("/a/b.ms") == "/a";
	assert dirname("/a.ms") == "/";
}

test "request carries id, method and params" {
	const r = lspJsonOf(lspRequest("\"r1\"", "client/registerCapability", "{}"));
	assert r.id.asString() == "r1";
	assert r.method.asString() == "client/registerCapability";
}

test "protocol still serves the wire vocabulary the handlers import from it" {
	assert lspJsonString("a") == "\"a\"";
	assert lspFormatMessage("{}") == "Content-Length: 2\r\n\r\n{}";
	assert lspUriToPath(lspPathToUri("/a/b.ms")) == "/a/b.ms";
}
