// LSP replay scenarios as data: each names its drains and checks a transcript,
// so the in-memory driver and a real-process driver run the same cases.

import { lspFormatMessage, lspJsonString, lspPathToUri } from "./protocol";
import { lspSplitFrames } from "./transport";
import { parseJson } from "std/serialize/json/parser";
import { stringify } from "std/serialize/json/stringify";
import { JsonKind, JsonValue } from "std/serialize/json/types";
import {
	getDynamicField,
	setDynamicField,
	at,
	asInt32,
	asString,
} from "std/serialize/json/accessors";
import { jsonNull, jsonString } from "std/serialize/json/builder";
import { ensureDir, writeFile } from "std/fs";
import { dirname } from "std/fs/path";

export class LspReplay {
	messages: JsonValue[];
	exitCode: int32;
	drainsConsumed: int32;
}

export type LspBatching = "exact" | "any";

export interface LspProbe {
	uri: string;
	line: int32;
	character: int32;
}

export interface LspPublication {
	afterDrain: int32;
	uri: string;
}

// After each drain index in afterDrains the open documents are a checkpoint: a process
// driver compares the session there with a fresh server and with batch checking,
// asking hover and definition at every probe.
export interface LspCheckpoints {
	afterDrains: int32[];
	probes: LspProbe[];
	publications?: LspPublication[];
}

export interface LspProjectFile {
	path: string;
	text: string;
}

// A scenario with a project runs inside a directory holding these files; every
// PROJECT_URI in its drains and transcript names that directory.
export interface LspScenario {
	name: string;
	batching: LspBatching;
	drains: string[][];
	check: (r: LspReplay) => string;
	checkAnyBatching: ((r: LspReplay) => string) | null;
	checkpoints: LspCheckpoints | null;
	project: LspProjectFile[] | null;
}

export const PROJECT_URI = "file:///lspwire/";

export function projectUri(dir: string): string {
	return `${lspPathToUri(dir)}/`;
}

// Every frame of `wire` with `from` replaced by `to`, framed again.
export function replaceInFrames(
	wire: string,
	from: string,
	to: string,
): string {
	let out = "";
	for (const body of lspSplitFrames(wire)) {
		out += lspFormatMessage(body.split(from).join(to));
	}
	return out;
}

// Writes the project files under dir; returns the drains with PROJECT_URI moved there.
export function materialiseProject(
	files: LspProjectFile[],
	drains: string[][],
	dir: string,
): Result<string[][], string> {
	for (const file of files) {
		const path = `${dir}/${file.path}`;
		const parent = dirname(path);
		if (!ensureDir(parent).ok) {
			return Result.err(`cannot create ${parent}`);
		}
		const written = writeFile(path, file.text);
		if (!written.ok) {
			return Result.err(`cannot write ${path}`);
		}
	}
	const moved: string[][] = [];
	for (const drain of drains) {
		const frames: string[] = [];
		for (const frame of drain) {
			frames.push(replaceInFrames(frame, PROJECT_URI, projectUri(dir)));
		}
		moved.push(frames);
	}
	return Result.ok(moved);
}

export function lspTranscript(
	output: string,
	exitCode: int32,
	drainsConsumed: int32,
): LspReplay {
	const messages: JsonValue[] = [];
	for (const body of lspSplitFrames(output)) {
		const parsed = parseJson(body);
		if (!parsed.ok) {
			throw new Error("server frame is not JSON: " + body);
		}
		messages.push(parsed.value);
	}
	return { messages, exitCode, drainsConsumed };
}

// ===== Drain builders =====

export function frames(bodies: string[]): string[] {
	const out: string[] = [];
	for (const body of bodies) {
		out.push(lspFormatMessage(body));
	}
	return out;
}

export function request(
	idJson: string,
	method: string,
	params: string,
): string {
	return (
		`{"jsonrpc":"2.0","id":${idJson},"method":${lspJsonString(method)},"params":${params}}`
	);
}

export function notification(method: string, params: string): string {
	return (
		`{"jsonrpc":"2.0","method":${lspJsonString(method)},"params":${params}}`
	);
}

export function initializeDrain(): string[] {
	return frames([
		request("1", "initialize", "{\"capabilities\":{}}"),
		notification("initialized", "{}"),
	]);
}

export function openParams(uri: string, text: string): string {
	return (
		`{"textDocument":{"uri":${lspJsonString(uri)},"languageId":"metascript","version":1,"text":${lspJsonString(text)}}}`
	);
}

export function changeParams(
	uri: string,
	version: int32,
	text: string,
): string {
	return (
		`{"textDocument":{"uri":${lspJsonString(uri)},"version":${version}},"contentChanges":[{"text":${lspJsonString(text)}}]}`
	);
}

export function positionParams(
	uri: string,
	line: int32,
	character: int32,
): string {
	return (
		`{"textDocument":{"uri":${lspJsonString(uri)}},"position":{"line":${line},"character":${character}}}`
	);
}

export function referenceParams(
	uri: string,
	line: int32,
	character: int32,
	includeDeclaration: boolean,
): string {
	const at = positionParams(uri, line, character);
	return (
		at.byteSlice(0, at.byteLength - 1) +
		`,"context":{"includeDeclaration":${includeDeclaration ? "true" : "false"}}}`
	);
}

const BAD_VALUE = "export const value: int32 = \"wrong\";";
const GOOD_VALUE = "export const value: int32 = 42;";
const NOT_ASSIGNABLE = "Type 'string' is not assignable to type 'int32'";
const TWO_CONSTS = "const a = 1;\nconst b = a;";

// ===== Transcript readers =====
// Every reader is total: a missing message or field reads as a value the
// check reports, so a check names the first wrong field instead of throwing.

export function idKey(id: JsonValue): string {
	return match (id.kind) {
		JsonKind.Int => "n:" + id.intVal,
		JsonKind.String => "s:" + id.strVal,
		_ => "",
	};
}

export function hasKey(m: JsonValue, key: string): boolean {
	return m.kind == JsonKind.Object && m.keys.indexOf(key) >= 0;
}

export function lspComparableAnswer(
	message: JsonValue,
	method: string,
): string {
	if (method != "textDocument/completion") {
		return stringify(message);
	}
	const copy = parseJson(stringify(message));
	if (!copy.ok) {
		throw new Error("completion answer cannot be compared: " + copy.error);
	}
	const result = copy.value.getDynamicField("result");
	const items =
		result.kind == JsonKind.Array ? result : result.getDynamicField("items");
	if (items.kind == JsonKind.Array) {
		for (const item of items.items) {
			if (hasKey(item, "data")) {
				item.setDynamicField("data", jsonString("opaque"));
			}
		}
	}
	return stringify(copy.value);
}

function comparableReplayJson(
	body: string,
	method: string = "textDocument/completion",
): string {
	const replay = lspTranscript(lspFormatMessage(body), 0, 0);
	return lspComparableAnswer(replay.messages[0], method);
}

test "completion array comparison ignores only opaque data contents" {
	const warm = `{"result":[{"label":"x","data":"warm"}]}`;
	const fresh = `{"result":[{"label":"x","data":{"source":"fresh"}}]}`;
	assert comparableReplayJson(warm) == comparableReplayJson(fresh);
}

test "completion list comparison ignores only opaque data contents" {
	const warm = `{"result":{"items":[{"label":"x","data":"warm"}]}}`;
	const fresh = `{"result":{"items":[{"label":"x","data":42}]}}`;
	assert comparableReplayJson(warm) == comparableReplayJson(fresh);
}

test "completion comparison preserves data presence even when null" {
	const absent = `{"result":[{"label":"x"}]}`;
	const present = `{"result":[{"label":"x","data":null}]}`;
	assert comparableReplayJson(absent) != comparableReplayJson(present);
}

test "completion comparison preserves incomplete status" {
	const complete = `{"result":{"items":[{"data":0}],"isIncomplete":false}}`;
	const incomplete = `{"result":{"items":[{"data":0}],"isIncomplete":true}}`;
	assert comparableReplayJson(complete) != comparableReplayJson(incomplete);
}

test "completion comparison preserves item order" {
	const first =
		`{"result":[{"label":"a","data":0},` + `{"label":"b","data":0}]}`;
	const second =
		`{"result":[{"label":"b","data":0},` + `{"label":"a","data":0}]}`;
	assert comparableReplayJson(first) != comparableReplayJson(second);
}

test "completion comparison preserves details" {
	const first = `{"result":[{"data":0,"detail":"int32"}]}`;
	const second = `{"result":[{"data":0,"detail":"string"}]}`;
	assert comparableReplayJson(first) != comparableReplayJson(second);
}

test "completion comparison preserves replacement text" {
	const first = `{"result":[{"data":0,"textEdit":{"newText":"first"}}]}`;
	const second = `{"result":[{"data":0,"textEdit":{"newText":"second"}}]}`;
	assert comparableReplayJson(first) != comparableReplayJson(second);
}

test "completion comparison preserves replacement ranges" {
	const first =
		`{"result":[{"data":0,"textEdit":{"newText":"x","range":` +
		`{"start":{"line":0,"character":1},` +
		`"end":{"line":0,"character":2}}}}]}`;
	const second = first.replace(`"character":1`, `"character":0`);
	assert comparableReplayJson(first) != comparableReplayJson(second);
}

test "completion comparison preserves additional import edits" {
	const first =
		`{"result":[{"data":0,"additionalTextEdits":` +
		`[{"newText":"import a"}]}]}`;
	const second = first.replace("import a", "import b");
	assert comparableReplayJson(first) != comparableReplayJson(second);
}

test "completion comparison preserves nested documentation data" {
	const first = `{"result":[{"data":0,"documentation":{"data":"first"}}]}`;
	const second = `{"result":[{"data":0,"documentation":{"data":"second"}}]}`;
	assert comparableReplayJson(first) != comparableReplayJson(second);
}

test "non-completion comparison preserves data contents" {
	const first = `{"result":[{"data":"first"}]}`;
	const second = `{"result":[{"data":"second"}]}`;
	assert comparableReplayJson(first, "textDocument/codeAction") !=
		comparableReplayJson(second, "textDocument/codeAction");
}

test "completion comparison leaves the original message unchanged" {
	const body = `{"result":[{"label":"x","data":"original"}]}`;
	const message = lspTranscript(lspFormatMessage(body), 0, 0).messages[0];
	const before = stringify(message);
	lspComparableAnswer(message, "textDocument/completion");
	assert stringify(message) == before;
}

test "completion comparison preserves error answers" {
	const body = `{"error":{"code":-32603,"message":"failure","data":"kept"}}`;
	assert comparableReplayJson(body) == body;
}

test "completion comparison preserves response identity" {
	const first = `{"id":"cp1-1","result":[{"data":0}]}`;
	const second = `{"id":"cp1-2","result":[{"data":0}]}`;
	assert comparableReplayJson(first) != comparableReplayJson(second);
}

test "completion comparison distinguishes null from an empty list" {
	assert comparableReplayJson(`{"result":null}`) !=
		comparableReplayJson(`{"result":[]}`);
}

function render(v: JsonValue): string {
	return match (v.kind) {
		JsonKind.Null => "null",
		JsonKind.Bool => v.boolVal ? "true" : "false",
		JsonKind.Number => "" + v.numVal,
		JsonKind.Int => "" + v.intVal,
		JsonKind.String => lspJsonString(v.strVal),
		JsonKind.Array => "array",
		JsonKind.Object => "object",
	};
}

function field(m: JsonValue, path: string): string {
	let v = m;
	for (const key of path.split(".")) {
		if (!hasKey(v, key)) {
			return "absent";
		}
		v = v.getDynamicField(key);
	}
	return render(v);
}

function messageAt(r: LspReplay, index: int32): JsonValue {
	return index < r.messages.length ? r.messages[index] : jsonNull();
}

function answersTo(r: LspReplay, key: string): JsonValue[] {
	const found: JsonValue[] = [];
	for (const m of r.messages) {
		if (idKey(m.getDynamicField("id")) == key) {
			found.push(m);
		}
	}
	return found;
}

function onlyAnswer(r: LspReplay, key: string): Result<JsonValue, string> {
	const found = answersTo(r, key);
	if (found.length != 1) {
		return Result.err(
			"expected one answer to " + key + ", got " + found.length,
		);
	}
	return Result.ok(found[0]);
}

function answerField(r: LspReplay, key: string, path: string): string {
	const answer = onlyAnswer(r, key);
	if (!answer.ok) {
		return answer.error;
	}
	return field(answer.value, path);
}

function published(r: LspReplay, uri: string): JsonValue[] {
	const found: JsonValue[] = [];
	for (const m of r.messages) {
		if (
			field(m, "method") == lspJsonString("textDocument/publishDiagnostics") &&
			field(m, "params.uri") == lspJsonString(uri)
		) {
			found.push(m.getDynamicField("params").getDynamicField("diagnostics"));
		}
	}
	return found;
}

function publishedCounts(r: LspReplay, uri: string): string {
	const counts: string[] = [];
	for (const diagnostics of published(r, uri)) {
		counts.push(
			diagnostics.kind == JsonKind.Array
				? "" + diagnostics.items.length
				: render(diagnostics),
		);
	}
	return "[" + counts.join(",") + "]";
}

function finalDiagnosticCount(r: LspReplay, uri: string): string {
	const all = published(r, uri);
	if (all.length == 0) {
		return "no publish";
	}
	const last = all[all.length - 1];
	return last.kind == JsonKind.Array ? "" + last.items.length : render(last);
}

function diagnosticAt(
	r: LspReplay,
	uri: string,
	publish: int32,
	index: int32,
): JsonValue {
	const all = published(r, uri);
	return publish < all.length ? all[publish].at(index) : jsonNull();
}

function spanOf(diagnostic: JsonValue): string {
	const range = diagnostic.getDynamicField("range");
	const start = range.getDynamicField("start");
	const end = range.getDynamicField("end");
	return (
		start.getDynamicField("line").asInt32(-1) +
		":" +
		start.getDynamicField("character").asInt32(-1) +
		"-" +
		end.getDynamicField("line").asInt32(-1) +
		":" +
		end.getDynamicField("character").asInt32(-1)
	);
}

// Every diagnostic of the n-th publish for uri as "span severity message", joined by "; ".
function publishedAt(r: LspReplay, uri: string, publish: int32): string {
	const all = published(r, uri);
	if (publish >= all.length) {
		return "no publish " + publish;
	}
	const diagnostics = all[publish];
	if (diagnostics.kind != JsonKind.Array) {
		return render(diagnostics);
	}
	const items: string[] = [];
	for (const d of diagnostics.items) {
		items.push(
			spanOf(d) + " " + field(d, "severity") + " " + field(d, "message"),
		);
	}
	return "[" + items.join("; ") + "]";
}

function lastPublished(r: LspReplay, uri: string): string {
	const count = published(r, uri).length;
	return count == 0 ? "no publish" : publishedAt(r, uri, (count - 1) as int32);
}

function definitionSpan(r: LspReplay, key: string): string {
	const answer = onlyAnswer(r, key);
	if (!answer.ok) {
		return answer.error;
	}
	const result = answer.value.getDynamicField("result");
	if (result.kind != JsonKind.Array || result.items.length != 1) {
		return "no location";
	}
	return spanOf(result.items[0]);
}

// ===== Checks =====

function sameText(what: string, expected: string, got: string): string {
	return expected == got
		? ""
		: what + ": expected " + expected + ", got " + got;
}

function sameCount(what: string, expected: int32, got: int32): string {
	return expected == got
		? ""
		: what + ": expected " + expected + ", got " + got;
}

function firstFailure(results: string[]): string {
	for (const failure of results) {
		if (failure != "") {
			return failure;
		}
	}
	return "";
}

function requestKeys(drains: string[][]): string[] {
	const keys: string[] = [];
	for (const drain of drains) {
		for (const frame of drain) {
			for (const body of lspSplitFrames(frame)) {
				const parsed = parseJson(body);
				if (
					parsed.ok &&
					hasKey(parsed.value, "id") &&
					hasKey(parsed.value, "method")
				) {
					keys.push(idKey(parsed.value.getDynamicField("id")));
				}
			}
		}
	}
	return keys;
}

function everyRequestAnsweredOnce(r: LspReplay, drains: string[][]): string {
	for (const key of requestKeys(drains)) {
		const failure = sameCount("answers to " + key, 1, answersTo(r, key).length);
		if (failure != "") {
			return failure;
		}
	}
	return "";
}

// ===== Scenarios =====

function openWithErrorThenFix(): LspScenario {
	const uri = "file:///lspwire/open.ms";
	return {
		name: "initialize, open with an error, then a fix clears it",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, BAD_VALUE)),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(uri, 2, GOOD_VALUE),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameCount("messages", 3, r.messages.length),
				sameText(
					"first message id",
					"n:1",
					idKey(messageAt(r, 0).getDynamicField("id")),
				),
				sameText(
					"textDocumentSync",
					"1",
					field(messageAt(r, 0), "result.capabilities.textDocumentSync"),
				),
				sameText(
					"hoverProvider",
					"true",
					field(messageAt(r, 0), "result.capabilities.hoverProvider"),
				),
				sameText(
					"diagnostic counts per publish",
					"[1,0]",
					publishedCounts(r, uri),
				),
				sameText(
					"publish 0 message",
					lspJsonString(NOT_ASSIGNABLE),
					field(diagnosticAt(r, uri, 0, 0), "message"),
				),
				sameText(
					"publish 0 severity",
					"1",
					field(diagnosticAt(r, uri, 0, 0), "severity"),
				),
				sameText(
					"publish 0 span",
					"0:28-0:29",
					spanOf(diagnosticAt(r, uri, 0, 0)),
				),
				sameCount("exit code", 0, r.exitCode),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1, 2],
			probes: [{ uri, line: 0, character: 13 }],
		},
		project: null,
	};
}

function multibyteContentLength(): LspScenario {
	const uri = "file:///lspwire/multibyte.ms";
	return {
		name: "Content-Length counts bytes of a multibyte request body",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification(
					"textDocument/didOpen",
					`{"textDocument":{"uri":"${uri}","languageId":"metascript","version":1,"text":"/*é😀*/ export const value: int32 = \\"wrong\\";\\nexport const w = value;"}}`,
				),
				request(
					"\"é😀-1\"",
					"textDocument/definition",
					positionParams(uri, 1, 17),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"diagnostic counts per publish",
					"[1]",
					publishedCounts(r, uri),
				),
				sameText(
					"publish 0 span",
					"0:36-0:37",
					spanOf(diagnosticAt(r, uri, 0, 0)),
				),
				sameText(
					"s:é😀-1 definition",
					"0:21-0:26",
					definitionSpan(r, "s:é😀-1"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1],
			probes: [
				{ uri, line: 1, character: 17 },
				{ uri, line: 0, character: 22 },
			],
		},
		project: null,
	};
}

function twoEditsOneDrain(): LspScenario {
	const uri = "file:///lspwire/coalesce.ms";
	const drains = [
		initializeDrain(),
		frames([notification("textDocument/didOpen", openParams(uri, GOOD_VALUE))]),
		frames([
			notification("textDocument/didChange", changeParams(uri, 2, BAD_VALUE)),
			notification("textDocument/didChange", changeParams(uri, 3, GOOD_VALUE)),
		]),
	];
	return {
		name: "two edits in one drain publish once",
		batching: "exact",
		drains,
		check: (r: LspReplay) =>
			sameText(
				"diagnostic counts per publish",
				"[0,0]",
				publishedCounts(r, uri),
			),
		checkAnyBatching: (r: LspReplay) =>
			firstFailure([
				everyRequestAnsweredOnce(r, drains),
				sameText("final diagnostic count", "0", finalDiagnosticCount(r, uri)),
			]),
		checkpoints: null,
		project: null,
	};
}

function twoEditsTwoDrains(): LspScenario {
	const uri = "file:///lspwire/split.ms";
	return {
		name: "two edits in two drains publish twice",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, GOOD_VALUE)),
			]),
			frames([
				notification("textDocument/didChange", changeParams(uri, 2, BAD_VALUE)),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(uri, 3, GOOD_VALUE),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"diagnostic counts per publish",
					"[0,1,0]",
					publishedCounts(r, uri),
				),
				sameText(
					"publish 1 message",
					lspJsonString(NOT_ASSIGNABLE),
					field(diagnosticAt(r, uri, 1, 0), "message"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [2],
			probes: [{ uri, line: 0, character: 13 }],
		},
		project: null,
	};
}

function requestBetweenEdits(): LspScenario {
	const uri = "file:///lspwire/between.ms";
	return {
		name: "a request between two edits answers the edit before it",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, TWO_CONSTS)),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(uri, 2, "\n" + TWO_CONSTS),
				),
				request("3", "textDocument/definition", positionParams(uri, 2, 10)),
				notification(
					"textDocument/didChange",
					changeParams(uri, 3, "\n\n" + TWO_CONSTS),
				),
			]),
			frames([
				request("4", "textDocument/definition", positionParams(uri, 3, 10)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText("n:3 definition", "1:6-1:7", definitionSpan(r, "n:3")),
				sameText("n:4 definition", "2:6-2:7", definitionSpan(r, "n:4")),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [3],
			probes: [
				{ uri, line: 3, character: 10 },
				{ uri, line: 1, character: 10 },
			],
		},
		project: null,
	};
}

function supersededAndCoalesced(): LspScenario {
	const uri = "file:///lspwire/superseded.ms";
	const document = `{"textDocument":{"uri":${lspJsonString(uri)}}`;
	const drains = [
		initializeDrain(),
		frames([notification("textDocument/didOpen", openParams(uri, GOOD_VALUE))]),
		frames([
			request(
				"5",
				"textDocument/inlayHint",
				document +
					`,"range":{"start":{"line":0,"character":0},"end":{"line":1,"character":0}}}`,
			),
			notification("textDocument/didChange", changeParams(uri, 2, BAD_VALUE)),
			request("6", "textDocument/semanticTokens/full", document + "}"),
			request("7", "textDocument/semanticTokens/full", document + "}"),
		]),
	];
	return {
		name: "superseded and coalesced requests answer ContentModified",
		batching: "exact",
		drains,
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"n:5 error.code",
					"-32801",
					answerField(r, "n:5", "error.code"),
				),
				sameText(
					"n:6 error.code",
					"-32801",
					answerField(r, "n:6", "error.code"),
				),
				sameText(
					"n:7 result.data",
					"array",
					answerField(r, "n:7", "result.data"),
				),
				sameText(
					"diagnostic counts per publish",
					"[0,1]",
					publishedCounts(r, uri),
				),
			]),
		checkAnyBatching: (r: LspReplay) =>
			firstFailure([
				everyRequestAnsweredOnce(r, drains),
				sameText("final diagnostic count", "1", finalDiagnosticCount(r, uri)),
			]),
		checkpoints: null,
		project: null,
	};
}

function idsComeBackExactly(): LspScenario {
	const uri = "file:///lspwire/ids.ms";
	return {
		name: "request ids come back exactly, number and string",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, TWO_CONSTS)),
			]),
			frames([
				request("0", "textDocument/definition", positionParams(uri, 1, 10)),
				request("42", "textDocument/definition", positionParams(uri, 1, 10)),
				request("\"42\"", "textDocument/definition", positionParams(uri, 1, 10)),
				request("\"req-α\"", "textDocument/hover", positionParams(uri, 1, 6)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText("n:0 definition", "0:6-0:7", definitionSpan(r, "n:0")),
				sameText("n:42 definition", "0:6-0:7", definitionSpan(r, "n:42")),
				sameText("s:42 definition", "0:6-0:7", definitionSpan(r, "s:42")),
				sameText(
					"s:req-α result",
					"object",
					answerField(r, "s:req-α", "result"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function shutdownWaitsForExit(): LspScenario {
	return {
		name: "shutdown answers null and the server waits for exit",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([request("9", "shutdown", "null")]),
			frames([notification("exit", "null")]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameCount("messages", 2, r.messages.length),
				sameText("n:9 result", "null", answerField(r, "n:9", "result")),
				sameCount("drains consumed", 3, r.drainsConsumed),
				sameCount("exit code", 0, r.exitCode),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function afterShutdown(): LspScenario {
	const uri = "file:///lspwire/aftershutdown.ms";
	return {
		name: "after shutdown a request answers InvalidRequest and a notification is dropped",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, GOOD_VALUE)),
			]),
			frames([request("9", "shutdown", "null")]),
			frames([
				request("10", "textDocument/definition", positionParams(uri, 0, 0)),
				notification("textDocument/didChange", changeParams(uri, 2, BAD_VALUE)),
				request("11", "shutdown", "null"),
			]),
			frames([notification("exit", "null")]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText("n:9 result", "null", answerField(r, "n:9", "result")),
				sameText(
					"n:10 error.code",
					"-32600",
					answerField(r, "n:10", "error.code"),
				),
				sameText(
					"n:11 error.code",
					"-32600",
					answerField(r, "n:11", "error.code"),
				),
				sameText(
					"diagnostic counts per publish",
					"[0]",
					publishedCounts(r, uri),
				),
				sameCount("exit code", 0, r.exitCode),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function exitAfterShutdown(): LspScenario {
	const uri = "file:///lspwire/exit.ms";
	return {
		name: "exit after shutdown ends the loop at once with code 0",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				request("9", "shutdown", "null"),
				notification("exit", "null"),
				request("10", "textDocument/hover", positionParams(uri, 0, 0)),
			]),
			frames([request("11", "textDocument/hover", positionParams(uri, 0, 0))]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameCount("exit code", 0, r.exitCode),
				sameCount("answers to n:10", 0, answersTo(r, "n:10").length),
				sameCount("answers to n:11", 0, answersTo(r, "n:11").length),
				sameCount("drains consumed", 2, r.drainsConsumed),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function exitWithoutShutdown(): LspScenario {
	return {
		name: "exit without shutdown ends the loop with code 1",
		batching: "any",
		drains: [initializeDrain(), frames([notification("exit", "null")])],
		check: (r: LspReplay) =>
			firstFailure([
				sameCount("exit code", 1, r.exitCode),
				sameCount("messages", 1, r.messages.length),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function closedBeforeExit(): LspScenario {
	return {
		name: "input closed before exit ends the loop with code 0",
		batching: "any",
		drains: [initializeDrain()],
		check: (r: LspReplay) => sameCount("exit code", 0, r.exitCode),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function bodyCutShort(): LspScenario {
	const body = request("9", "shutdown", "null");
	return {
		name: "a body cut short by EOF is not processed and ends the server with code 1",
		batching: "any",
		drains: [
			initializeDrain(),
			["Content-Length: " + (body.byteLength + 10) + "\r\n\r\n" + body],
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameCount("answers to n:9", 0, answersTo(r, "n:9").length),
				sameCount("exit code", 1, r.exitCode),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function headerCutShort(): LspScenario {
	return {
		name: "a header cut short by EOF ends the server with code 0",
		batching: "any",
		drains: [initializeDrain(), ["Content-Length: 30\r\n"]],
		check: (r: LspReplay) =>
			firstFailure([
				sameCount("messages", 1, r.messages.length),
				sameCount("exit code", 0, r.exitCode),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function cancelledInDrain(): LspScenario {
	const uri = "file:///lspwire/cancel.ms";
	const drains = [
		initializeDrain(),
		frames([notification("textDocument/didOpen", openParams(uri, TWO_CONSTS))]),
		frames([
			request("4", "textDocument/definition", positionParams(uri, 1, 10)),
			request("\"four\"", "textDocument/definition", positionParams(uri, 1, 10)),
			request("5", "textDocument/definition", positionParams(uri, 1, 10)),
			notification("$/cancelRequest", "{\"id\":4}"),
			notification("$/cancelRequest", "{\"id\":\"four\"}"),
			notification("$/cancelRequest", "{\"id\":99}"),
		]),
		frames([
			request("6", "textDocument/definition", positionParams(uri, 1, 10)),
		]),
		frames([notification("$/cancelRequest", "{\"id\":6}")]),
	];
	return {
		name: "a cancelled request still in the drain answers RequestCancelled",
		batching: "exact",
		drains,
		check: (r: LspReplay) =>
			firstFailure([
				sameText("n:4 result", "absent", answerField(r, "n:4", "result")),
				sameText(
					"n:4 error.code",
					"-32800",
					answerField(r, "n:4", "error.code"),
				),
				sameText(
					"n:4 error.message",
					lspJsonString("RequestCancelled"),
					answerField(r, "n:4", "error.message"),
				),
				sameText("s:four result", "absent", answerField(r, "s:four", "result")),
				sameText(
					"s:four error.code",
					"-32800",
					answerField(r, "s:four", "error.code"),
				),
				sameText(
					"s:four error.message",
					lspJsonString("RequestCancelled"),
					answerField(r, "s:four", "error.message"),
				),
				sameText("n:5 definition", "0:6-0:7", definitionSpan(r, "n:5")),
				sameText("n:6 definition", "0:6-0:7", definitionSpan(r, "n:6")),
				sameCount("answers to n:99", 0, answersTo(r, "n:99").length),
			]),
		checkAnyBatching: (r: LspReplay) =>
			firstFailure([
				everyRequestAnsweredOnce(r, drains),
				sameText("final diagnostic count", "0", finalDiagnosticCount(r, uri)),
			]),
		checkpoints: null,
		project: null,
	};
}

// The oracles below are written from the source text: UTF-16 columns counted by hand.

const MB_LINE = "/*é😀*/ export const value: int32 = \"wrong\";";
const MB_USE = "export const w = value;";

function positionEditsShiftRanges(): LspScenario {
	const uri = "file:///lspwire/shift.ms";
	const shifted =
		"// ñ😀\n/*é😀*/ /*😀*/ export const value: int32 = \"wrong\";\n" + MB_USE;
	const fixed =
		"// ñ😀\n/*é😀*/ /*😀*/ export const value: int32 = 42;\n" + MB_USE;
	const notAssignable = lspJsonString(NOT_ASSIGNABLE);
	const drains = [
		initializeDrain(),
		frames([
			notification(
				"textDocument/didOpen",
				openParams(uri, MB_LINE + "\n" + MB_USE),
			),
			request("11", "textDocument/definition", positionParams(uri, 1, 17)),
		]),
		frames([
			notification("textDocument/didChange", changeParams(uri, 2, shifted)),
			request("12", "textDocument/definition", positionParams(uri, 2, 17)),
		]),
		frames([
			notification("textDocument/didChange", changeParams(uri, 3, fixed)),
			request("13", "textDocument/definition", positionParams(uri, 2, 17)),
		]),
	];
	return {
		name: "position edits past non-ASCII text shift the diagnostic and the definition, a fix clears it",
		batching: "any",
		drains,
		check: (r: LspReplay) =>
			firstFailure([
				everyRequestAnsweredOnce(r, drains),
				sameText(
					"publish 0",
					"[0:36-0:37 1 " + notAssignable + "]",
					publishedAt(r, uri, 0),
				),
				sameText("n:11 definition", "0:21-0:26", definitionSpan(r, "n:11")),
				sameText(
					"publish 1",
					"[1:43-1:44 1 " + notAssignable + "]",
					publishedAt(r, uri, 1),
				),
				sameText("n:12 definition", "1:28-1:33", definitionSpan(r, "n:12")),
				sameText("publish 2", "[]", publishedAt(r, uri, 2)),
				sameText("n:13 definition", "1:28-1:33", definitionSpan(r, "n:13")),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1, 2, 3],
			probes: [
				{ uri, line: 2, character: 17 },
				{ uri, line: 1, character: 17 },
				{ uri, line: 1, character: 30 },
			],
		},
		project: null,
	};
}

function dependencyEditsRecheckDependent(): LspScenario {
	const dep = "file:///lspwire/dep/b.ms";
	const user = "file:///lspwire/dep/a.ms";
	const depInt = "export const value: int32 = 42;";
	const depString = "export const value: string = \"x\";";
	const wantsString =
		"import { value } from \"./b\";\nconst s: string = value;\nexport const t = s;";
	const wantsInt =
		"import { value } from \"./b\";\nconst n: int32 = value;\nexport const t = n;";
	return {
		name: "a dependency edit re-checks the dependent and clears or raises its diagnostic",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(dep, depInt))]),
			frames([
				notification("textDocument/didOpen", openParams(user, wantsString)),
			]),
			frames([
				notification("textDocument/didChange", changeParams(dep, 2, depString)),
			]),
			frames([
				notification("textDocument/didChange", changeParams(user, 2, wantsInt)),
			]),
			frames([
				notification("textDocument/didChange", changeParams(dep, 3, depInt)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"a.ms publish 0 start and message",
					"1:18 " +
						lspJsonString("Type 'int32' is not assignable to type 'string'"),
					spanOf(diagnosticAt(r, user, 0, 0)).split("-")[0] +
						" " +
						field(diagnosticAt(r, user, 0, 0), "message"),
				),
				sameText(
					"a.ms after b.ms exports a string",
					"[]",
					publishedAt(r, user, 1),
				),
				sameText(
					"a.ms publish 2 start and message",
					"1:17 " +
						lspJsonString("Type 'string' is not assignable to type 'int32'"),
					spanOf(diagnosticAt(r, user, 2, 0)).split("-")[0] +
						" " +
						field(diagnosticAt(r, user, 2, 0), "message"),
				),
				sameText(
					"a.ms after b.ms exports an int32 again",
					"[]",
					lastPublished(r, user),
				),
				sameText("b.ms last publish", "[]", lastPublished(r, dep)),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [2, 3, 4, 5],
			probes: [
				{ uri: user, line: 1, character: 18 },
				{ uri: user, line: 0, character: 9 },
			],
		},
		project: null,
	};
}

function cancelledWorkDoesNotPoison(): LspScenario {
	const uri = "file:///lspwire/cancelok.ms";
	const good =
		"// café ☕\nexport const value: int32 = 42;\nexport const w = value;";
	const bad =
		"// café ☕\nexport const value: int32 = \"wrong\";\nexport const w = value;";
	const drains = [
		initializeDrain(),
		frames([notification("textDocument/didOpen", openParams(uri, good))]),
		frames([
			notification("textDocument/didChange", changeParams(uri, 2, bad)),
			request("20", "textDocument/hover", positionParams(uri, 2, 17)),
			request("21", "textDocument/definition", positionParams(uri, 2, 17)),
			notification("$/cancelRequest", "{\"id\":20}"),
			notification("$/cancelRequest", "{\"id\":21}"),
		]),
		frames([
			request("22", "textDocument/definition", positionParams(uri, 2, 17)),
		]),
		frames([
			notification("textDocument/didChange", changeParams(uri, 3, good)),
			notification("$/cancelRequest", "{\"id\":99}"),
		]),
	];
	const afterCancel = (r: LspReplay) =>
		firstFailure([
			everyRequestAnsweredOnce(r, drains),
			sameText(
				"publish 1",
				"[1:28-1:29 1 " + lspJsonString(NOT_ASSIGNABLE) + "]",
				publishedAt(r, uri, 1),
			),
			sameText("n:22 definition", "1:13-1:18", definitionSpan(r, "n:22")),
			sameText("last publish", "[]", lastPublished(r, uri)),
		]);
	return {
		name: "cancelled requests do not poison the checks after them",
		batching: "exact",
		drains,
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"n:20 error.code",
					"-32800",
					answerField(r, "n:20", "error.code"),
				),
				sameText(
					"n:21 error.code",
					"-32800",
					answerField(r, "n:21", "error.code"),
				),
				sameText(
					"diagnostic counts per publish",
					"[0,1,0]",
					publishedCounts(r, uri),
				),
				afterCancel(r),
			]),
		checkAnyBatching: afterCancel,
		checkpoints: {
			afterDrains: [2, 3, 4],
			probes: [
				{ uri, line: 2, character: 17 },
				{ uri, line: 1, character: 14 },
			],
		},
		project: null,
	};
}

function unusedImportWarnsInEditorAndBatch(): LspScenario {
	const uri = "file:///lspwire/warn.ms";
	const text = "import { exists } from \"std/fs\";\nexport const v: int32 = 1;";
	return {
		name: "an unused import warns in the editor and in batch checking",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(uri, text))]),
		],
		check: (r: LspReplay) =>
			sameText(
				"publish 0",
				"[0:9-0:15 2 " +
					lspJsonString("'exists' is imported but never used") +
					"]",
				publishedAt(r, uri, 0),
			),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1],
			probes: [{ uri, line: 0, character: 10 }],
		},
		project: null,
	};
}

const WHEN_FAST =
	"let n: int32 = 0;\nwhen (fast) { n = 1; } else { n = \"slow\"; }\nconsole.log(n);\n";
const HELLO = "export function hello(): int32 { return 7; }\n";

function buildConfigReachesEditor(): LspScenario {
	const globals = PROJECT_URI + "globals.ms";
	const defines = PROJECT_URI + "defines.ms";
	const deps = PROJECT_URI + "deps.ms";
	const build =
		"const config = { globalImports: [\"./helper\"], defines: { fast: true }, deps: { \"lib\": \"file:./deplib\" } };\nexport default config;\n";
	return {
		name: "build.ms config reaches the editor as it reaches batch checking",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification(
					"textDocument/didOpen",
					openParams(globals, "const n: int32 = hello();\nconsole.log(n);\n"),
				),
				notification("textDocument/didOpen", openParams(defines, WHEN_FAST)),
				notification(
					"textDocument/didOpen",
					openParams(
						deps,
						"import { libVal } from \"lib/val\";\nconst n: int32 = libVal();\nconsole.log(n);\n",
					),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText("globals.ms publish 0", "[]", publishedAt(r, globals, 0)),
				sameText("defines.ms publish 0", "[]", publishedAt(r, defines, 0)),
				sameText("deps.ms publish 0", "[]", publishedAt(r, deps, 0)),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1],
			probes: [
				{ uri: globals, line: 0, character: 18 },
				{ uri: deps, line: 1, character: 18 },
			],
		},
		project: [
			{ path: "build.ms", text: build },
			{ path: "helper.ms", text: HELLO },
			{
				path: "deplib/val.ms",
				text: "export function libVal(): int32 { return 3; }\n",
			},
		],
	};
}

function twoProjectsKeepTheirConfig(): LspScenario {
	const fast = PROJECT_URI + "fast/defines.ms";
	const greet = PROJECT_URI + "greet/globals.ms";
	const greetText =
		"let n: int32 = hello();\nwhen (fast) { n = \"leaked\"; }\nconsole.log(n);\n";
	return {
		name: "two projects in one session each keep their own build.ms",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(fast, WHEN_FAST)),
			]),
			frames([
				notification("textDocument/didOpen", openParams(greet, greetText)),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(fast, 2, WHEN_FAST + "// edited\n"),
				),
				notification(
					"textDocument/didChange",
					changeParams(greet, 2, greetText + "// edited\n"),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText("fast/defines.ms publish 0", "[]", publishedAt(r, fast, 0)),
				sameText("greet/globals.ms publish 0", "[]", publishedAt(r, greet, 0)),
				sameText("fast/defines.ms last publish", "[]", lastPublished(r, fast)),
				sameText(
					"greet/globals.ms last publish",
					"[]",
					lastPublished(r, greet),
				),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [2, 3],
			probes: [{ uri: greet, line: 0, character: 16 }],
		},
		project: [
			{
				path: "fast/build.ms",
				text: "const config = { defines: { fast: true } };\nexport default config;\n",
			},
			{
				path: "greet/build.ms",
				text: "const config = { globalImports: [\"./helper\"] };\nexport default config;\n",
			},
			{ path: "greet/helper.ms", text: HELLO },
		],
	};
}

function globalImportMacroExpands(): LspScenario {
	const uri = PROJECT_URI + "twice.ms";
	const mac =
		"import { Node } from \"std/meta\";\nexport macro twice(n: Node): Node {\n\treturn quote { (${n} * 2) };\n}\n";
	return {
		name: "a macro from a build.ms global import expands in the editor",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification(
					"textDocument/didOpen",
					openParams(uri, "const n: int32 = twice(3);\nconsole.log(n);\n"),
				),
			]),
		],
		check: (r: LspReplay) =>
			sameText("twice.ms publish 0", "[]", publishedAt(r, uri, 0)),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1],
			probes: [{ uri, line: 0, character: 18 }],
		},
		project: [
			{
				path: "build.ms",
				text: "const config = { globalImports: [\"./mac\"] };\nexport default config;\n",
			},
			{ path: "mac.ms", text: mac },
		],
	};
}

const KEEP_NODE =
	"import { Node, childCount } from \"std/meta\";\nexport macro keepNode(n: Node): Node {\n\tconst count = childCount(n);\n\treturn n;\n}\n";

function macroPassesMetaNode(imported: boolean): LspScenario {
	const uri = imported ? PROJECT_URI + "user.ms" : "file:///lspwire/keepNode.ms";
	const use = "const answer = keepNode(1);\nconsole.log(answer);\n";
	const text = imported ? "import { keepNode } from \"./keep\";\n" + use : KEEP_NODE + use;
	return {
		name: imported
			? "an imported macro passes its std/meta Node to a std/meta function"
			: "a macro passes its std/meta Node to a std/meta function",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(uri, text))]),
		],
		check: (r: LspReplay) => sameText("publish 0", "[]", publishedAt(r, uri, 0)),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1],
			probes: [{ uri, line: imported ? 1 : 5, character: 16 }],
		},
		project: imported ? [{ path: "keep.ms", text: KEEP_NODE }] : null,
	};
}

function sharedDepResolvesPerProject(): LspScenario {
	const aPlain = PROJECT_URI + "a/plain.ms";
	const aGeneric = PROJECT_URI + "a/generic.ms";
	const bPlain = PROJECT_URI + "b/plain.ms";
	const bGeneric = PROJECT_URI + "b/generic.ms";
	const plain =
		"import { v } from \"lib/lib\";\nconst n: int32 = v;\nconsole.log(n);\n";
	const generic =
		"import { pick } from \"lib/lib\";\nconst n: int32 = pick<int32>(3);\nconsole.log(n);\n";
	const build =
		"const config = { deps: { \"lib\": \"file:../shared\", \"cfg\": \"file:./cfg\" } };\nexport default config;\n";
	const lib =
		"import { confValue } from \"cfg/conf\";\nexport const v = confValue();\nexport function pick<T>(x: T): int32 {\n\treturn confValue();\n}\n";
	return {
		name: "a dependency shared by two projects resolves through each project's own deps",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(aPlain, plain)),
				notification("textDocument/didOpen", openParams(aGeneric, generic)),
			]),
			frames([
				notification("textDocument/didOpen", openParams(bPlain, plain)),
				notification("textDocument/didOpen", openParams(bGeneric, generic)),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(aPlain, 2, plain + "// edited\n"),
				),
				notification(
					"textDocument/didChange",
					changeParams(aGeneric, 2, generic + "// edited\n"),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText("a/plain.ms publish 0", "[]", publishedAt(r, aPlain, 0)),
				sameText("a/generic.ms publish 0", "[]", publishedAt(r, aGeneric, 0)),
				publishedAt(r, bPlain, 0) == "[]"
					? "b/plain.ms publish 0: expected b's string confValue to refuse int32, got []"
					: "",
				publishedAt(r, bGeneric, 0) == "[]"
					? "b/generic.ms publish 0: expected b's string confValue to refuse int32, got []"
					: "",
				sameText("a/plain.ms last publish", "[]", lastPublished(r, aPlain)),
				sameText("a/generic.ms last publish", "[]", lastPublished(r, aGeneric)),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [2, 3],
			probes: [{ uri: bPlain, line: 1, character: 17 }],
		},
		project: [
			{ path: "shared/lib.ms", text: lib },
			{ path: "a/build.ms", text: build },
			{
				path: "a/cfg/conf.ms",
				text: "export function confValue(): int32 { return 1; }\n",
			},
			{ path: "b/build.ms", text: build },
			{
				path: "b/cfg/conf.ms",
				text: "export function confValue(): string { return \"b\"; }\n",
			},
		],
	};
}

const SHAPES =
	"export class Box {\n\tv: int32;\n\tconstructor(v: int32) {\n\t\tthis.v = v;\n\t}\n}\nexport class Holder<T> {\n\titem: T;\n\tconstructor(item: T) {\n\t\tthis.item = item;\n\t}\n}\nexport function takeBox(b: Box): int32 {\n\treturn b.v;\n}\n";
const SHAPE_MAKERS =
	"export function mkBox(): Box {\n\treturn new Box(4);\n}\nexport function mkHolder(): Holder<Box> {\n\treturn new Holder<Box>(new Box(5));\n}\nexport function readBox(b: Box): int32 {\n\treturn b.v;\n}\n";
const SHAPE_USER =
	"import { Box, Holder, takeBox } from \"./shapes\";\nconst b: Box = mkBox();\nconst h: Holder<Box> = mkHolder();\nconsole.log(takeBox(b) + readBox(new Box(7)) + h.item.v);\n";

function globalImportSharesClassIdentity(): LspScenario {
	const uri = PROJECT_URI + "use.ms";
	return {
		name: "a class reached through a build.ms global import is the class its importer names",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, SHAPE_USER)),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(uri, 2, SHAPE_USER + "// edited\n"),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText("use.ms publish 0", "[]", publishedAt(r, uri, 0)),
				sameText("use.ms last publish", "[]", lastPublished(r, uri)),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1, 2],
			probes: [{ uri, line: 1, character: 16 }],
		},
		project: [
			{
				path: "build.ms",
				text: "const config = { globalImports: [\"./makers\"] };\nexport default config;\n",
			},
			{
				path: "makers.ms",
				text: "import { Box, Holder } from \"./shapes\";\n" + SHAPE_MAKERS,
			},
			{ path: "shapes.ms", text: SHAPES },
		],
	};
}

function globalImportSharesMacroModuleIdentity(): LspScenario {
	const uri = PROJECT_URI + "use.ms";
	const twice =
		"import { Node } from \"std/meta\";\nexport macro twice(n: Node): Node {\n\treturn quote { (${n} * 2) };\n}\n";
	const user =
		"import { Box, Holder, takeBox, twice } from \"./shapes\";\nconst h: Holder<Box> = mkHolder();\nconsole.log(takeBox(h.item) + readBox(mkBox()) + twice(1));\n";
	return {
		name: "a generic class from a macro module reached through a build.ms global import keeps its identity",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(uri, user))]),
		],
		check: (r: LspReplay) =>
			sameText("use.ms publish 0", "[]", publishedAt(r, uri, 0)),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1],
			probes: [{ uri, line: 1, character: 26 }],
		},
		project: [
			{
				path: "build.ms",
				text: "const config = { globalImports: [\"./makers\"] };\nexport default config;\n",
			},
			{
				path: "makers.ms",
				text: "import { Box, Holder } from \"./shapes\";\n" + SHAPE_MAKERS,
			},
			{ path: "shapes.ms", text: twice + SHAPES },
		],
	};
}

function containsText(what: string, needle: string, got: string): string {
	return got.includes(needle)
		? ""
		: what + ": expected to contain " + needle + ", got " + got;
}

function lacksText(what: string, needle: string, got: string): string {
	return got.includes(needle)
		? what + ": expected no " + needle + ", got " + got
		: "";
}

const MAKERS_PROJECT: LspProjectFile[] = [
	{
		path: "build.ms",
		text: "const config = { globalImports: [\"./makers\"] };\nexport default config;\n",
	},
	{
		path: "makers.ms",
		text: "import { Box, Holder } from \"./shapes\";\n" + SHAPE_MAKERS,
	},
	{ path: "shapes.ms", text: SHAPES },
];

function globalImportEditReachesItsUsers(): LspScenario {
	const uri = PROJECT_URI + "use.ms";
	const makers = PROJECT_URI + "makers.ms";
	const makersText = "import { Box, Holder } from \"./shapes\";\n" + SHAPE_MAKERS;
	return {
		name: "an edit to a build.ms global import reaches the modules that use its names",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification(
					"textDocument/didOpen",
					openParams(uri, "console.log(readBox(mkBox()));\n"),
				),
			]),
			frames([
				notification("textDocument/didOpen", openParams(makers, makersText)),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(
						makers,
						2,
						makersText.replace("function mkBox(", "function mkBoxRenamed("),
					),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText("use.ms publish 0", "[]", publishedAt(r, uri, 0)),
				containsText(
					"use.ms after makers.ms renames mkBox",
					"Undefined variable 'mkBox'",
					lastPublished(r, uri),
				),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1, 3],
			probes: [{ uri, line: 0, character: 22 }],
		},
		project: MAKERS_PROJECT,
	};
}

function globalImportClosureSeesNoGlobals(): LspScenario {
	const uri = PROJECT_URI + "shapes.ms";
	return {
		name: "a module a build.ms global import reaches does not see the global import, as in batch checking",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification(
					"textDocument/didOpen",
					openParams(
						uri,
						SHAPES +
							"export function viaGlobal(): int32 {\n\treturn readBox(mkBox());\n}\n",
					),
				),
			]),
		],
		check: (r: LspReplay) =>
			containsText(
				"shapes.ms publish 0",
				"Undefined variable 'readBox'",
				publishedAt(r, uri, 0),
			),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1],
			probes: [{ uri, line: 16, character: 10 }],
		},
		project: MAKERS_PROJECT,
	};
}

function genericReadsItsModuleConst(): LspScenario {
	const uri = PROJECT_URI + "use.ms";
	const user =
		"import { capped, nested, cappedByConsts } from \"./rows\";\nconsole.log(capped<int32>([1, 2]) + nested<string>([\"a\"]) + cappedByConsts<int32>([3]));\n";
	const rows =
		"import { otherLimit } from \"./consts\";\nconst limit = 32;\nexport function capped<T>(items: T[]): number {\n\treturn Math.min(limit, items.length);\n}\nexport function nested<T>(items: T[]): number {\n\treturn capped<T>(items);\n}\nexport function cappedByConsts<T>(items: T[]): number {\n\treturn Math.min(otherLimit, items.length);\n}\n";
	return {
		name: "a generic instantiated from an importer reads its module's inferred const",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(uri, user))]),
		],
		check: (r: LspReplay) =>
			lacksText("use.ms publish 0", "instantiation", publishedAt(r, uri, 0)),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1],
			probes: [{ uri, line: 1, character: 14 }],
		},
		project: [
			{ path: "rows.ms", text: rows },
			{ path: "consts.ms", text: "export const otherLimit = 16;\n" },
		],
	};
}

const EACH_MODULE =
	"import { helper } from \"./node\";\nimport { twice } from \"./mac\";\nexport function each<T>(x: T): number {\n\treturn helper(twice(1));\n}\n";
const EACH_MACRO =
	"import { Node } from \"std/meta\";\nexport macro twice(n: Node): Node {\n\treturn quote { (${n} * 2) };\n}\n";
const EACH_HELPER =
	"export function helper(n: number): number {\n\treturn n;\n}\n";

// each.ms imports a macro module, so the editor binds it apart from the check that imports it.
function genericFromMacroImporterReadsItsImports(
	throughGlobal: boolean,
): LspScenario {
	const uri = PROJECT_URI + "use.ms";
	const from = throughGlobal ? "./g" : "./each";
	const user = `import { each } from "${from}";\nconst n = each<string>("a");\nconsole.log(n);\n`;
	const project: LspProjectFile[] = [
		{ path: "each.ms", text: EACH_MODULE },
		{ path: "node.ms", text: EACH_HELPER },
		{ path: "mac.ms", text: EACH_MACRO },
	];
	if (throughGlobal) {
		project.push({ path: "g.ms", text: "export { each } from \"./each\";\n" });
		project.push({
			path: "build.ms",
			text: "const config = { globalImports: [\"./g\"] };\nexport default config;\n",
		});
	}
	const reached = throughGlobal
		? " reached through a build.ms global import"
		: "";
	return {
		name: `a generic from a module that imports a macro${reached} reads that module's imports`,
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(uri, user))]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(uri, 2, user.replace("\"a\"", "\"b\"")),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				lacksText("use.ms publish 0", "instantiation", publishedAt(r, uri, 0)),
				lacksText(
					"use.ms last publish",
					"instantiation",
					lastPublished(r, uri),
				),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1, 2],
			probes: [{ uri, line: 1, character: 10 }],
		},
		project,
	};
}

function globalImportsSeenInOrder(): LspScenario {
	const uri = PROJECT_URI + "c2.ms";
	const seesFirst = "export function d2(): int32 {\n\treturn f1();\n}\n";
	return {
		name: "a module the second build.ms global import reaches sees the first one only",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, seesFirst)),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(uri, 2, seesFirst.replace("f1()", "f2()")),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				lacksText(
					"c2.ms calling the first global import",
					"Undefined",
					publishedAt(r, uri, 0),
				),
				containsText(
					"c2.ms calling the second global import",
					"Undefined variable 'f2'",
					lastPublished(r, uri),
				),
			]),
		checkAnyBatching: null,
		checkpoints: { afterDrains: [1], probes: [{ uri, line: 1, character: 9 }] },
		project: [
			{
				path: "build.ms",
				text: "const config = { globalImports: [\"./g1\", \"./g2\"] };\nexport default config;\n",
			},
			{
				path: "g1.ms",
				text: "import { d1 } from \"./c1\";\nexport function f1(): int32 {\n\treturn d1();\n}\n",
			},
			{
				path: "c1.ms",
				text: "export function d1(): int32 {\n\treturn 1;\n}\n",
			},
			{
				path: "g2.ms",
				text: "import { d2 } from \"./c2\";\nexport function f2(): int32 {\n\treturn d2() + f1();\n}\n",
			},
			{ path: "c2.ms", text: seesFirst },
			{ path: "use.ms", text: "console.log(f1() + f2());\n" },
		],
	};
}

function modulePassSurvivesProjectSwitch(): LspScenario {
	const use = PROJECT_URI + "a/use.ms";
	const other = PROJECT_URI + "b/main.ms";
	const pass =
		"import { Node } from \"std/meta\";\nexport macro keep(mod: Node): Node {\n\treturn mod;\n}\nexport function helper(): int32 {\n\treturn 2;\n}\n";
	return {
		name: "a build.ms module pass still applies after the session checked another project",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification(
					"textDocument/didOpen",
					openParams(use, "console.log(helper());\n"),
				),
			]),
			frames([
				notification(
					"textDocument/didOpen",
					openParams(other, "console.log(1);\n"),
				),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(use, 2, "console.log(helper() + 1);\n"),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText("a/use.ms publish 0", "[]", publishedAt(r, use, 0)),
				sameText("a/use.ms after b/main.ms", "[]", lastPublished(r, use)),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1, 3],
			probes: [{ uri: use, line: 0, character: 14 }],
		},
		project: [
			{
				path: "a/build.ms",
				text: "const config = { globalImports: [{ from: \"./pass\", modulePass: \"keep\" }] };\nexport default config;\n",
			},
			{ path: "a/pass.ms", text: pass },
			{
				path: "b/build.ms",
				text: "const config = {};\nexport default config;\n",
			},
		],
	};
}

function scalarText(v: JsonValue): string {
	return match (v.kind) {
		JsonKind.String => v.strVal,
		JsonKind.Int => "" + v.intVal,
		JsonKind.Number => "" + v.numVal,
		_ => "",
	};
}

function answerResult(r: LspReplay, key: string): JsonValue {
	const answer = onlyAnswer(r, key);
	return answer.ok ? answer.value.getDynamicField("result") : jsonNull();
}

function cursorAtEnd(uri: string, text: string): string {
	const lines = text.split("\n");
	const last = lines.length - 1;
	return positionParams(uri, last as int32, lines[last].length as int32);
}

function completionRows(r: LspReplay, key: string): string[] {
	const result = answerResult(r, key);
	if (result.kind != JsonKind.Array) {
		return ["not a completion list: " + render(result)];
	}
	const keyed: string[] = [];
	for (const item of result.items) {
		const label = scalarText(item.getDynamicField("label"));
		const row =
			label +
			"|" +
			scalarText(item.getDynamicField("kind")) +
			"|" +
			scalarText(item.getDynamicField("detail"));
		keyed.push(
			scalarText(item.getDynamicField("sortText")) + "\t" + label + "\t" + row,
		);
	}
	keyed.sort();
	const rows: string[] = [];
	for (const entry of keyed) {
		rows.push(entry.split("\t")[2]);
	}
	return rows;
}

function sameRows(what: string, expected: string[], got: string[]): string {
	return sameText(
		what,
		"[" + expected.join(", ") + "]",
		"[" + got.join(", ") + "]",
	);
}

function sortTextOf(r: LspReplay, key: string, label: string): string {
	const result = answerResult(r, key);
	if (result.kind != JsonKind.Array) {
		return "absent";
	}
	for (const item of result.items) {
		if (scalarText(item.getDynamicField("label")) == label) {
			return scalarText(item.getDynamicField("sortText"));
		}
	}
	return "absent";
}

function sortsBefore(
	r: LspReplay,
	key: string,
	first: string,
	second: string,
): string {
	const a = sortTextOf(r, key, first);
	const b = sortTextOf(r, key, second);
	if (a == "absent" || b == "absent" || !(a < b)) {
		return (
			first +
			" must sort before " +
			second +
			": sortText " +
			a +
			" against " +
			b
		);
	}
	return "";
}

function signatureSummary(r: LspReplay, key: string): string {
	const result = answerResult(r, key);
	const signatures = result.getDynamicField("signatures");
	if (signatures.kind != JsonKind.Array) {
		return "no signatures: " + render(result);
	}
	const activeSignature = result.getDynamicField("activeSignature").asInt32(-1);
	const active = signatures.at(activeSignature);
	const labels: string[] = [];
	const parameters = active.getDynamicField("parameters");
	if (parameters.kind == JsonKind.Array) {
		for (const parameter of parameters.items) {
			labels.push(scalarText(parameter.getDynamicField("label")));
		}
	}
	return (
		"signatures " +
		signatures.items.length +
		", activeSignature " +
		activeSignature +
		", activeParameter " +
		result.getDynamicField("activeParameter").asInt32(-1) +
		", label " +
		scalarText(active.getDynamicField("label")) +
		", parameters [" +
		labels.join(", ") +
		"]"
	);
}

function hoverSummary(r: LspReplay, key: string): string {
	const result = answerResult(r, key);
	if (result.kind != JsonKind.Object) {
		return "no hover: " + render(result);
	}
	return (
		scalarText(result.getDynamicField("contents").getDynamicField("value")) +
		" @ " +
		spanOf(result)
	);
}

const SEMANTIC_ROW_TYPES = [
	"class",
	"property",
	"parameter",
	"function",
	"variable",
];

function semanticRows(r: LspReplay, key: string): string[] {
	const legend = answerResult(r, "n:1")
		.getDynamicField("capabilities")
		.getDynamicField("semanticTokensProvider")
		.getDynamicField("legend");
	const types = legend.getDynamicField("tokenTypes");
	const modifiers = legend.getDynamicField("tokenModifiers");
	const data = answerResult(r, key).getDynamicField("data");
	if (
		data.kind != JsonKind.Array ||
		types.kind != JsonKind.Array ||
		modifiers.kind != JsonKind.Array
	) {
		return ["no token data"];
	}
	const rows: string[] = [];
	let line: int32 = 0;
	let col: int32 = 0;
	for (let i = 0; i + 4 < data.items.length; i += 5) {
		const deltaLine = data.items[i].asInt32(0);
		line += deltaLine;
		col =
			deltaLine == 0
				? col + data.items[i + 1].asInt32(0)
				: data.items[i + 1].asInt32(0);
		const typeIndex = data.items[i + 3].asInt32(-1);
		const typeName =
			typeIndex >= 0 && typeIndex < types.items.length
				? scalarText(types.items[typeIndex])
				: "type#" + typeIndex;
		if (!SEMANTIC_ROW_TYPES.includes(typeName)) {
			continue;
		}
		const bits = data.items[i + 4].asInt32(0);
		const names: string[] = [];
		for (let b = 0; b < modifiers.items.length; b++) {
			if ((bits & (1 << b)) != 0) {
				names.push(scalarText(modifiers.items[b]));
			}
		}
		rows.push(
			line +
				":" +
				col +
				"+" +
				data.items[i + 2].asInt32(0) +
				" " +
				typeName +
				(names.length > 0 ? " " + names.join("+") : ""),
		);
	}
	return rows;
}

const POINT_SOURCE =
	"interface Point {\n\tx: int32;\n\ty: int32;\n\tlabel?: string;\n}\nconst p: Point = { x: 1, y: 2 };\np.";
const COUNTER_SOURCE =
	"class Counter {\n\tcount: int32;\n\tlabel: string;\n\tconstructor() {\n\t\tthis.count = 0;\n\t\tthis.label = \"c\";\n\t}\n\tbump(by: int32): int32 {\n\t\treturn this.count + by;\n\t}\n\treset(): void {\n\t\tthis.count = 0;\n\t}\n}\nconst k = new Counter();\nk.";

// `hash` is the prelude's extension on every type, so every member list carries it.
function memberCompletionKinds(): LspScenario {
	const point = "file:///lspwire/point.ms";
	const counter = "file:///lspwire/counter.ms";
	return {
		name: "member completion lists exactly the members, fields as Field and methods as Method",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(point, POINT_SOURCE)),
				notification(
					"textDocument/didOpen",
					openParams(counter, COUNTER_SOURCE),
				),
			]),
			frames([
				request(
					"10",
					"textDocument/completion",
					cursorAtEnd(point, POINT_SOURCE),
				),
				request(
					"11",
					"textDocument/completion",
					cursorAtEnd(counter, COUNTER_SOURCE),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameRows(
					"p. on an interface value",
					[
						"hash|2|() => int64",
						"label|5|string | null",
						"x|5|int32",
						"y|5|int32",
					],
					completionRows(r, "n:10"),
				),
				sameRows(
					"k. on a class instance",
					[
						"bump|2|(by: int32) => int32",
						"count|5|int32",
						"hash|2|() => int64",
						"label|5|string",
						"reset|2|() => void",
					],
					completionRows(r, "n:11"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

const SCOPE_SOURCE =
	"import { exists } from \"std/fs\";\nfunction helper(): int32 {\n\treturn 1;\n}\nconst total = 5;\nfunction run(): void {\n\tconst local = 2;\n\t\n}\n";

function scopeCompletionTiers(): LspScenario {
	const uri = "file:///lspwire/scope.ms";
	return {
		name: "scope completion lists the function's locals and sorts the file's names before keywords",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, SCOPE_SOURCE)),
			]),
			frames([
				request("10", "textDocument/completion", positionParams(uri, 7, 1)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"a local shares the file's tier",
					"11",
					sortTextOf(r, "n:10", "local"),
				),
				sameText(
					"an import shares the file's tier",
					"11",
					sortTextOf(r, "n:10", "exists"),
				),
				sortsBefore(r, "n:10", "helper", "const"),
				sortsBefore(r, "n:10", "local", "const"),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

const BOX_SOURCE =
	"class Box<T> {\n\titem: T;\n\tconstructor(item: T) {\n\t\tthis.item = item;\n\t}\n\tget(): T {\n\t\treturn this.item;\n\t}\n\tput(v: T): void {\n\t\tthis.item = v;\n\t}\n}\nconst b = new Box<string>(\"a\");\nb.";
const OPTIONAL_SOURCE =
	"interface Cfg {\n\tport: int32;\n\thost: string;\n}\nfunction find(): Cfg | null {\n\treturn null;\n}\nconst c = find();\nc?.";

function genericAndOptionalCompletion(): LspScenario {
	const box = "file:///lspwire/box.ms";
	const optional = "file:///lspwire/optional.ms";
	return {
		name: "completion after . on a generic instance and after ?. on an optional value",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(box, BOX_SOURCE)),
				notification(
					"textDocument/didOpen",
					openParams(optional, OPTIONAL_SOURCE),
				),
			]),
			frames([
				request("10", "textDocument/completion", cursorAtEnd(box, BOX_SOURCE)),
				request(
					"11",
					"textDocument/completion",
					cursorAtEnd(optional, OPTIONAL_SOURCE),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameRows(
					"b. on Box<string>",
					[
						"get|2|() => string",
						"hash|2|() => int64",
						"item|5|string",
						"put|2|(v: string) => void",
					],
					completionRows(r, "n:10"),
				),
				sameRows(
					"c?. on Cfg | null",
					["hash|2|() => int64", "host|5|string", "port|5|int32"],
					completionRows(r, "n:11"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

const CALLS_SOURCE =
	"function clamp(value: int32, low: int32, high: int32): int32 {\n\treturn value < low ? low : value > high ? high : value;\n}\nconst r = clamp(5, 1, 9);\nconst t = clamp(clamp(1, 2, 3), 4, 5);\n";

function clampSignature(activeParameter: int32): string {
	return (
		"signatures 1, activeSignature 0, activeParameter " +
		activeParameter +
		", label clamp(value: int32, low: int32, high: int32): int32, parameters [value: int32, low: int32, high: int32]"
	);
}

function signatureHelpFollowsTheArgument(): LspScenario {
	const uri = "file:///lspwire/calls.ms";
	return {
		name: "signature help names the signature and the argument under the cursor",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, CALLS_SOURCE)),
			]),
			frames([
				request("10", "textDocument/signatureHelp", positionParams(uri, 3, 16)),
				request("11", "textDocument/signatureHelp", positionParams(uri, 3, 19)),
				request("12", "textDocument/signatureHelp", positionParams(uri, 3, 22)),
				request("13", "textDocument/signatureHelp", positionParams(uri, 4, 28)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"cursor at the 1st argument",
					clampSignature(0),
					signatureSummary(r, "n:10"),
				),
				sameText(
					"cursor at the 2nd argument",
					clampSignature(1),
					signatureSummary(r, "n:11"),
				),
				sameText(
					"cursor at the 3rd argument",
					clampSignature(2),
					signatureSummary(r, "n:12"),
				),
				sameText(
					"3rd argument of the inner call",
					clampSignature(2),
					signatureSummary(r, "n:13"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function signatureHelpAfterNestedCall(): LspScenario {
	const uri = "file:///lspwire/nested.ms";
	return {
		name: "signature help after a nested call counts only the outer call's arguments",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, CALLS_SOURCE)),
			]),
			frames([
				request("10", "textDocument/signatureHelp", positionParams(uri, 4, 32)),
			]),
		],
		check: (r: LspReplay) =>
			sameText(
				"2nd argument of the outer call",
				clampSignature(1),
				signatureSummary(r, "n:10"),
			),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function hoverInsideToken(): LspScenario {
	const uri = "file:///lspwire/inside.ms";
	return {
		name: "hover inside an identifier answers the range of the whole identifier",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, CALLS_SOURCE)),
			]),
			frames([request("10", "textDocument/hover", positionParams(uri, 3, 12))]),
		],
		check: (r: LspReplay) =>
			sameText(
				"hover inside clamp",
				"```metascript\nfunction clamp(value: int32, low: int32, high: int32): int32\n``` @ 3:10-3:15",
				hoverSummary(r, "n:10"),
			),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function hoverShowsDeclarations(): LspScenario {
	const uri = "file:///lspwire/hover.ms";
	const clamp =
		"```metascript\nfunction clamp(value: int32, low: int32, high: int32): int32\n```";
	return {
		name: "hover answers the exact markdown and range of a function and a const",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, CALLS_SOURCE)),
			]),
			frames([
				request("10", "textDocument/hover", positionParams(uri, 3, 10)),
				request("11", "textDocument/hover", positionParams(uri, 3, 6)),
				request("12", "textDocument/hover", positionParams(uri, 0, 9)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"hover on the call clamp",
					clamp + " @ 3:10-3:15",
					hoverSummary(r, "n:10"),
				),
				sameText(
					"hover on const r",
					"```metascript\nconst r: int32\n``` @ 3:6-3:7",
					hoverSummary(r, "n:11"),
				),
				sameText(
					"hover on the declaration clamp",
					clamp + " @ 0:9-0:14",
					hoverSummary(r, "n:12"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1],
			probes: [{ uri, line: 3, character: 10 }, { uri, line: 3, character: 6 }],
		},
		project: null,
	};
}

const FIELD_DOC_SOURCE =
	"/** The Box doc. */\ninterface Box {\n\t/** The n doc. */\n\tn: int32;\n\t/** The inner doc. */\n\tinner: Inner;\n}\n/** The Inner doc. */\ninterface Inner {\n\t/** The deep doc. */\n\tdeep: int32;\n}\n/** The Crate doc. */\nclass Crate {\n\t/** The weight doc. */\n\tweight: int32 = 1;\n}\nconst b: Box = { n: 1, inner: { deep: 2 } };\nconst x = b.n;\nconst y = b.inner.deep;\nconst k = new Crate();\nconst z = k.weight;\n";

function hoverShowsTheFieldDocAtItsUses(): LspScenario {
	const uri = "file:///lspwire/fielddoc.ms";
	const field = (
		owner: string,
		name: string,
		doc: string,
		span: string,
	): string =>
		"```metascript\n(property) " +
		owner +
		"." +
		name +
		": int32\n```\n\n---\n\n" +
		doc +
		" @ " +
		span;
	return {
		name: "hover on a field read answers the field's own doc, not its container's",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, FIELD_DOC_SOURCE)),
			]),
			frames([
				request("10", "textDocument/hover", positionParams(uri, 3, 1)),
				request("11", "textDocument/hover", positionParams(uri, 18, 12)),
				request("12", "textDocument/hover", positionParams(uri, 19, 18)),
				request("13", "textDocument/hover", positionParams(uri, 21, 12)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"interface field at its declaration",
					field("Box", "n", "The n doc.", "3:1-3:2"),
					hoverSummary(r, "n:10"),
				),
				sameText(
					"interface field at a read",
					field("Box", "n", "The n doc.", "18:12-18:13"),
					hoverSummary(r, "n:11"),
				),
				sameText(
					"field of a field at a read",
					field("Inner", "deep", "The deep doc.", "19:18-19:22"),
					hoverSummary(r, "n:12"),
				),
				sameText(
					"class field at a read",
					field("Crate", "weight", "The weight doc.", "21:12-21:18"),
					hoverSummary(r, "n:13"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

const BUILT_BY_MACRO_USER =
	"const value: int32 = 3;\nconst a: int32 = callsHelper(value);\nconst b: int32 = forward(value);\n";
const BUILT_BY_MACRO_MODULE =
	"import { Node, NodeKind, bindSym } from \"std/meta\";\n/** The helper doc. */\nexport function helper(v: int32): int32 {\n\treturn v;\n}\nexport macro callsHelper(n: Node): Node {\n\tconst callee = bindSym(\"helper\")!;\n\tcallee.line = n.line;\n\tcallee.column = n.column - 1;\n\treturn { kind: NodeKind.CallExpr, callee, arguments: [n], isDirectCall: false, resolvedOverloadIdx: -1 };\n}\nexport macro forward(n: Node): Node {\n\treturn quote { (${n}) };\n}\n";

function positionsBuiltByAMacroAnswerNothing(): LspScenario {
	const uri = PROJECT_URI + "user.ms";
	const value = (span: string): string =>
		"```metascript\nconst value: int32\n``` @ " + span;
	return {
		name: "a node a macro builds answers no hover or definition, an argument it forwards still does",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification(
					"textDocument/didOpen",
					openParams(uri, BUILT_BY_MACRO_USER),
				),
			]),
			frames([
				request("10", "textDocument/hover", positionParams(uri, 1, 17)),
				request("11", "textDocument/hover", positionParams(uri, 1, 29)),
				request("12", "textDocument/hover", positionParams(uri, 2, 25)),
				request("13", "textDocument/definition", positionParams(uri, 1, 17)),
				request("14", "textDocument/definition", positionParams(uri, 1, 29)),
				request("15", "textDocument/hover", positionParams(uri, 1, 28)),
				request("16", "textDocument/definition", positionParams(uri, 1, 28)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText("diagnostics", "[]", publishedAt(r, uri, 0)),
				sameText(
					"hover on the macro name",
					"```metascript\n(macro) callsHelper: unknown\n``` @ 1:17-1:28",
					hoverSummary(r, "n:10"),
				),
				sameText(
					"hover on the argument beside a built callee",
					value("1:29-1:34"),
					hoverSummary(r, "n:11"),
				),
				sameText(
					"hover on the argument a quote forwards",
					value("2:25-2:30"),
					hoverSummary(r, "n:12"),
				),
				sameText(
					"definition on the macro name",
					"5:13-5:24",
					definitionSpan(r, "n:13"),
				),
				sameText(
					"definition on the argument beside a built callee",
					"0:6-0:11",
					definitionSpan(r, "n:14"),
				),
				sameText(
					"hover where only the built callee sits",
					"no hover: null",
					hoverSummary(r, "n:15"),
				),
				sameText(
					"definition where only the built callee sits",
					"no location",
					definitionSpan(r, "n:16"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: [
			{
				path: "build.ms",
				text: "const config = { globalImports: [\"./mac\"] };\nexport default config;\n",
			},
			{ path: "mac.ms", text: BUILT_BY_MACRO_MODULE },
		],
	};
}

const RETURNED_FROM_MODULE_LIB =
	"export function useParams(): Map<string, string> {\n\treturn new Map<string, string>();\n}\nexport function pairs<K, V>(k: K, v: V): Map<K, V> {\n\tconst m = new Map<K, V>();\n\tm.set(k, v);\n\treturn m;\n}\nexport class Box {\n\tn: int32 = 1;\n}\nexport function makeBox(): Box {\n\treturn new Box();\n}\n";
const RETURNED_FROM_MODULE_USER =
	"import { useParams, pairs, makeBox } from \"./lib\";\n\nconst slug = useParams();\nconst pm = pairs<string, int32>(\"a\", 1);\nconst bx = makeBox();\nconsole.log(slug.size, pm.size, bx.n);\n";

function hoverShowsTheTypeAnotherModuleReturns(): LspScenario {
	const uri = PROJECT_URI + "main.ms";
	return {
		name: "hover on a const set from another module's call shows the returned Map or class",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification(
					"textDocument/didOpen",
					openParams(uri, RETURNED_FROM_MODULE_USER),
				),
			]),
			frames([
				request("10", "textDocument/hover", positionParams(uri, 2, 6)),
				request("11", "textDocument/hover", positionParams(uri, 3, 6)),
				request("12", "textDocument/hover", positionParams(uri, 4, 6)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText("diagnostics", "[]", publishedAt(r, uri, 0)),
				sameText(
					"hover on a Map an imported function returns",
					"```metascript\nconst slug: Map<string, string>\n``` @ 2:6-2:10",
					hoverSummary(r, "n:10"),
				),
				sameText(
					"hover on a Map an imported generic returns",
					"```metascript\nconst pm: Map<string, int32>\n``` @ 3:6-3:8",
					hoverSummary(r, "n:11"),
				),
				sameText(
					"hover on a class instance an imported function returns",
					"```metascript\nconst bx: Box\n``` @ 4:6-4:8",
					hoverSummary(r, "n:12"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: [{ path: "lib.ms", text: RETURNED_FROM_MODULE_LIB }],
	};
}

const GENERIC_ALIAS_LIB =
	"type Wrap<T> = T;\nexport function wrap<T>(o: T): Wrap<T> {\n\treturn o;\n}\nexport function unwrap<T>(w: Wrap<T>): T {\n\treturn w;\n}\n";
const GENERIC_ALIAS_USER =
	"import { wrap, unwrap } from \"./lib\";\n\nconst w = wrap(1);\nconst u: int32 = unwrap(2);\nconsole.log(w, u);\n";

function openOverAModulesGenericAlias(): LspScenario {
	const uri = PROJECT_URI + "main.ms";
	return {
		name: "a module whose exported signatures name its own generic alias checks and answers hover in its importer",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(uri, GENERIC_ALIAS_USER))]),
			frames([request("10", "textDocument/hover", positionParams(uri, 2, 6))]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText("diagnostics", "[]", publishedAt(r, uri, 0)),
				containsText("hover on a const an aliased return sets", "const w", hoverSummary(r, "n:10")),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: [{ path: "lib.ms", text: GENERIC_ALIAS_LIB }],
	};
}

const SHADOWED_DOC_SOURCE =
	"function f(): int32 {\n\tconst JSON: int32 = 3;\n\treturn JSON;\n}\nconst s = JSON.stringify(1);\n";

function hoverDocFollowsTheSymbol(): LspScenario {
	const uri = "file:///lspwire/shadowdoc.ms";
	const intrinsic =
		"intrinsic object that provides functions to convert JavaScript values";
	return {
		name: "hover shows the built-in doc for the std JSON and none for a user binding spelled JSON",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification(
					"textDocument/didOpen",
					openParams(uri, SHADOWED_DOC_SOURCE),
				),
			]),
			frames([
				request("10", "textDocument/hover", positionParams(uri, 1, 8)),
				request("11", "textDocument/hover", positionParams(uri, 2, 9)),
				request("12", "textDocument/hover", positionParams(uri, 4, 11)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				lacksText(
					"hover on the user declaration",
					intrinsic,
					hoverSummary(r, "n:10"),
				),
				lacksText("hover on the user use", intrinsic, hoverSummary(r, "n:11")),
				containsText(
					"hover on the std JSON",
					intrinsic,
					hoverSummary(r, "n:12"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

const SHADOWED_CALL_SOURCE =
	"function pick(a: int32): int32 { return a; }\nfunction outer(): int32 {\n\tconst pick = (x: int32, y: int32): int32 => x + y;\n\treturn pick(1, 2);\n}\n";

function signatureHelpFollowsTheCalleeSymbol(): LspScenario {
	const uri = "file:///lspwire/shadowcall.ms";
	return {
		name: "signature help names the local binding a call resolves to, not the module function of the same name",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification(
					"textDocument/didOpen",
					openParams(uri, SHADOWED_CALL_SOURCE),
				),
			]),
			frames([
				request("10", "textDocument/signatureHelp", positionParams(uri, 3, 13)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"local pick shadows the module pick",
					"signatures 1, activeSignature 0, activeParameter 0, label pick(x: int32, y: int32): int32, parameters [x: int32, y: int32]",
					signatureSummary(r, "n:10"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function referenceRows(r: LspReplay, key: string): string {
	const result = answerResult(r, key);
	if (result.kind != JsonKind.Array) {
		return "no references: " + render(result);
	}
	const rows: string[] = [];
	for (const location of result.items) {
		rows.push(
			scalarText(location.getDynamicField("uri")) + " " + spanOf(location),
		);
	}
	return rows.join("; ");
}

function outlineTracksSourceRenameAndUndo(): LspScenario {
	const uri = "file:///lspwire/source-identity.ms";
	const original = "export const Az = 1;\n";
	return {
		name: "outline observes a source rename and undo without stale declarations",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(uri, original))]),
			frames([
				request(
					"10",
					"textDocument/documentSymbol",
					positionParams(uri, 0, 13),
				),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(uri, 2, "export const BY = 1;\n"),
				),
			]),
			frames([
				request(
					"11",
					"textDocument/documentSymbol",
					positionParams(uri, 0, 13),
				),
			]),
			frames([
				notification("textDocument/didChange", changeParams(uri, 3, original)),
			]),
			frames([
				request(
					"12",
					"textDocument/documentSymbol",
					positionParams(uri, 0, 13),
				),
			]),
		],
		check: (r: LspReplay) => {
			const ids = [10, 11, 12];
			const expected = ["Az", "BY", "Az"];
			for (let i = 0; i < ids.length; i++) {
				let found = false;
				for (const message of r.messages) {
					if (message.getDynamicField("id").asInt32() != ids[i]) {
						continue;
					}
					found = true;
					const result = message.getDynamicField("result");
					if (result.kind != JsonKind.Array || result.items.length != 1) {
						return `outline ${ids[i]} requires one declaration`;
					}
					const name = result.items[0].getDynamicField("name").asString();
					if (name != expected[i]) {
						return `outline ${ids[i]} expected ${expected[i]}, got ${name}`;
					}
				}
				if (!found) {
					return `missing outline ${ids[i]}`;
				}
			}
			return "";
		},
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function referencesHonorDeclarationContext(): LspScenario {
	const uri = "file:///lspwire/refs/flag.ms";
	const text = "const value = 1;\nconst result = value;\n";
	const all = `${uri} 0:6-0:11; ${uri} 1:15-1:20`;
	const uses = `${uri} 1:15-1:20`;
	const at = positionParams(uri, 0, 6);
	const fields = at.byteSlice(0, at.byteLength - 1);
	return {
		name: "references honor declaration context and reject missing or nonboolean flags",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(uri, text))]),
			frames([
				request(
					"10",
					"textDocument/references",
					referenceParams(uri, 0, 6, true),
				),
				request(
					"11",
					"textDocument/references",
					referenceParams(uri, 0, 6, false),
				),
				request(
					"12",
					"textDocument/references",
					referenceParams(uri, 1, 15, true),
				),
				request(
					"13",
					"textDocument/references",
					referenceParams(uri, 1, 15, false),
				),
				request("20", "textDocument/references", at),
				request("21", "textDocument/references", fields + ",\"context\":{}}"),
				request(
					"22",
					"textDocument/references",
					fields + ",\"context\":{\"includeDeclaration\":\"false\"}}",
				),
				request("23", "textDocument/references", fields + ",\"context\":null}"),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText("declaration with true", all, referenceRows(r, "n:10")),
				sameText("declaration with false", uses, referenceRows(r, "n:11")),
				sameText("use with true", all, referenceRows(r, "n:12")),
				sameText("use with false", uses, referenceRows(r, "n:13")),
				sameText(
					"missing context",
					"-32602",
					answerField(r, "n:20", "error.code"),
				),
				sameText(
					"missing flag",
					"-32602",
					answerField(r, "n:21", "error.code"),
				),
				sameText(
					"nonboolean flag",
					"-32602",
					answerField(r, "n:22", "error.code"),
				),
				sameText(
					"null context",
					"-32602",
					answerField(r, "n:23", "error.code"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function referencesFollowTheImportedSymbol(): LspScenario {
	const dep = "file:///lspwire/refs/b.ms";
	const user = "file:///lspwire/refs/a.ms";
	const depText = "export function f(): int32 { return 1; }";
	const userText = "import { f as g } from \"./b\";\nexport const t = g();";
	return {
		name: "references of an export include its uses under an import alias",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(dep, depText))]),
			frames([
				notification("textDocument/didOpen", openParams(user, userText)),
			]),
			frames([
				request(
					"10",
					"textDocument/references",
					referenceParams(dep, 0, 16, true),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				containsText(
					"the declaration",
					dep + " 0:16-0:17",
					referenceRows(r, "n:10"),
				),
				containsText(
					"the use through the alias g",
					user + " 1:17-1:18",
					referenceRows(r, "n:10"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function renameParams(
	uri: string,
	line: int32,
	character: int32,
	newName: string,
): string {
	const at = positionParams(uri, line, character);
	return at.slice(0, at.length - 1) + `,"newName":${lspJsonString(newName)}}`;
}

function renameRows(r: LspReplay, key: string, uri: string): string {
	const changes = answerResult(r, key).getDynamicField("changes");
	const edits = changes.getDynamicField(uri);
	if (edits.kind != JsonKind.Array) {
		return "none";
	}
	const rows: string[] = [];
	for (const edit of edits.items) {
		rows.push(spanOf(edit) + " " + scalarText(edit.getDynamicField("newText")));
	}
	return rows.join("; ");
}

function renameFollowsTheBindingOfAnImport(): LspScenario {
	const dep = "file:///lspwire/rename/b.ms";
	const user = "file:///lspwire/rename/a.ms";
	const depText = "export function f(): int32 { return 1; }";
	const userText = "import { f as g } from \"./b\";\nexport const t = g();";
	return {
		name: "rename through an import alias renames the local binding, and from the export keeps the alias",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(dep, depText))]),
			frames([
				notification("textDocument/didOpen", openParams(user, userText)),
			]),
			frames([
				request("10", "textDocument/rename", renameParams(user, 1, 17, "h")),
				request("11", "textDocument/rename", renameParams(dep, 0, 16, "h")),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"rename at the alias use, the importer",
					"0:14-0:15 h; 1:17-1:18 h",
					renameRows(r, "n:10", user),
				),
				sameText(
					"rename at the alias use, the exporter",
					"none",
					renameRows(r, "n:10", dep),
				),
				sameText(
					"rename at the export, the declaration",
					"0:16-0:17 h",
					renameRows(r, "n:11", dep),
				),
				sameText(
					"rename at the export, the importer",
					"0:9-0:10 h",
					renameRows(r, "n:11", user),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function renameEditsEachCallOnce(): LspScenario {
	const uri = "file:///lspwire/rename/calls.ms";
	const text =
		"function q(): int32 { return 1; }\nconst t = q() + q();\nconsole.log(t);";
	return {
		name: "rename of a called function edits each call once",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(uri, text))]),
			frames([
				request("10", "textDocument/rename", renameParams(uri, 1, 10, "h")),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"rename at a call",
					"0:9-0:10 h; 1:10-1:11 h; 1:16-1:17 h",
					renameRows(r, "n:10", uri),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function sortedUnique(items: string[]): string {
	const kept: string[] = [];
	for (const item of items) {
		if (kept.indexOf(item) < 0) {
			kept.push(item);
		}
	}
	kept.sort();
	return kept.join("; ");
}

function referenceFiles(r: LspReplay, key: string): string {
	const result = answerResult(r, key);
	if (result.kind != JsonKind.Array) {
		return "no references: " + render(result);
	}
	const uris: string[] = [];
	for (const location of result.items) {
		uris.push(scalarText(location.getDynamicField("uri")));
	}
	return sortedUnique(uris);
}

function referenceRowsIn(r: LspReplay, key: string, uri: string): string {
	const result = answerResult(r, key);
	if (result.kind != JsonKind.Array) {
		return "no references: " + render(result);
	}
	const rows: string[] = [];
	for (const location of result.items) {
		if (scalarText(location.getDynamicField("uri")) == uri) {
			rows.push(spanOf(location));
		}
	}
	return rows.join("; ");
}

function renameFiles(r: LspReplay, key: string): string {
	const changes = answerResult(r, key).getDynamicField("changes");
	return changes.kind == JsonKind.Object
		? sortedUnique(changes.keys)
		: "no changes: " + render(changes);
}

const NAV_LIB = PROJECT_URI + "lib.ms";
const NAV_ALIAS = PROJECT_URI + "alias.ms";
const NAV_PLAIN = PROJECT_URI + "plain.ms";
const NAV_BARREL = PROJECT_URI + "barrel.ms";
const NAV_VIA = PROJECT_URI + "via.ms";
const NAV_APP = PROJECT_URI + "app.ms";

const NAV_BUILD =
	"const config = { entry: \"./app\" };\nexport default config;\n";
const NAV_LIB_TEXT = "export function f(): int32 { return 1; }\n";
const NAV_ALIAS_TEXT =
	"import { f as g } from \"./lib\";\nexport const t = g();\n";
const NAV_PLAIN_TEXT =
	"import { f } from \"./lib\";\nexport const v = f();\nfunction shadow(): int32 {\n\tconst f = 2;\n\treturn f;\n}\n";
const NAV_BARREL_TEXT = "export { f } from \"./lib\";\n";
const NAV_VIA_TEXT = "import { f } from \"./barrel\";\nexport const w = f();\n";
const NAV_OTHER_TEXT = "export function f(): int32 { return 2; }\n";
const NAV_ORPHAN_TEXT = "import { f } from \"./lib\";\nexport const o = f();\n";
const NAV_APP_TEXT =
	"import { t } from \"./alias\";\nimport { v } from \"./plain\";\nimport { w } from \"./via\";\nimport { f as other } from \"./other\";\nconsole.log(t, v, w, other());\n";
const NAV_APP_WITHOUT_PLAIN =
	"import { t } from \"./alias\";\nimport { w } from \"./via\";\nimport { f as other } from \"./other\";\nconsole.log(t, w, other());\n";

const NAV_ALIAS_ROWS = "0:9-0:10; 0:14-0:15; 1:17-1:18";
const NAV_PLAIN_ROWS = "0:9-0:10; 1:17-1:18";

function navProject(): LspProjectFile[] {
	return [
		{ path: "build.ms", text: NAV_BUILD },
		{ path: "lib.ms", text: NAV_LIB_TEXT },
		{ path: "alias.ms", text: NAV_ALIAS_TEXT },
		{ path: "plain.ms", text: NAV_PLAIN_TEXT },
		{ path: "barrel.ms", text: NAV_BARREL_TEXT },
		{ path: "via.ms", text: NAV_VIA_TEXT },
		{ path: "other.ms", text: NAV_OTHER_TEXT },
		{ path: "orphan.ms", text: NAV_ORPHAN_TEXT },
		{ path: "app.ms", text: NAV_APP_TEXT },
	];
}

function navRequests(base: int32): string[] {
	return frames([
		request(
			"" + base,
			"textDocument/references",
			referenceParams(NAV_LIB, 0, 16, true),
		),
		request(
			"" + (base + 1),
			"textDocument/references",
			referenceParams(NAV_LIB, 0, 16, false),
		),
		request(
			"" + (base + 2),
			"textDocument/rename",
			renameParams(NAV_LIB, 0, 16, "h"),
		),
	]);
}

function navAnswers(
	r: LspReplay,
	phase: string,
	base: int32,
	plainReached: boolean,
): string {
	const kept: string[] = [NAV_LIB, NAV_ALIAS, NAV_BARREL, NAV_VIA];
	if (plainReached) {
		kept.push(NAV_PLAIN);
	}
	const withDecl = "n:" + base;
	const withoutDecl = "n:" + (base + 1);
	const renamed = "n:" + (base + 2);
	const plainRows = plainReached ? NAV_PLAIN_ROWS : "";
	const plainEdits = plainReached ? "0:9-0:10 h; 1:17-1:18 h" : "none";
	return firstFailure([
		sameText(
			phase + ": files with the declaration",
			sortedUnique(kept),
			referenceFiles(r, withDecl),
		),
		sameText(
			phase + ": the declaration",
			"0:16-0:17",
			referenceRowsIn(r, withDecl, NAV_LIB),
		),
		sameText(
			phase + ": the alias importer",
			NAV_ALIAS_ROWS,
			referenceRowsIn(r, withDecl, NAV_ALIAS),
		),
		sameText(
			phase + ": the plain importer, its shadowing local left out",
			plainRows,
			referenceRowsIn(r, withDecl, NAV_PLAIN),
		),
		sameText(
			phase + ": the declaration left out",
			"",
			referenceRowsIn(r, withoutDecl, NAV_LIB),
		),
		sameText(
			phase + ": the alias importer without the declaration",
			NAV_ALIAS_ROWS,
			referenceRowsIn(r, withoutDecl, NAV_ALIAS),
		),
		sameText(
			phase + ": the plain importer without the declaration",
			plainRows,
			referenceRowsIn(r, withoutDecl, NAV_PLAIN),
		),
		sameText(
			phase + ": the re-exporting importer without the declaration",
			referenceRowsIn(r, withDecl, NAV_VIA),
			referenceRowsIn(r, withoutDecl, NAV_VIA),
		),
		sameText(
			phase + ": files of rename",
			sortedUnique(kept),
			renameFiles(r, renamed),
		),
		sameText(
			phase + ": rename at the declaration",
			"0:16-0:17 h",
			renameRows(r, renamed, NAV_LIB),
		),
		sameText(
			phase + ": rename keeps the alias",
			"0:9-0:10 h",
			renameRows(r, renamed, NAV_ALIAS),
		),
		sameText(
			phase + ": rename of the plain importer",
			plainEdits,
			renameRows(r, renamed, NAV_PLAIN),
		),
	]);
}

function configuredEntryFixesTheNavigationUniverse(): LspScenario {
	return {
		name: "references and rename follow the configured entry's closure whichever importer is open",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(NAV_LIB, NAV_LIB_TEXT)),
			]),
			navRequests(10),
			frames([
				notification(
					"textDocument/didOpen",
					openParams(NAV_ALIAS, NAV_ALIAS_TEXT),
				),
			]),
			navRequests(20),
		],
		check: (r: LspReplay) =>
			firstFailure([
				navAnswers(r, "only the library open", 10, true),
				navAnswers(r, "an importer open too", 20, true),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: navProject(),
	};
}

const SUM_URI = "file:///lspwire/sum.ms";
const SUM_TEXT =
	"function sum(a: int32, b: int32): int32 {\n\treturn a + b;\n}\nconst total = sum(1, 2);\nconst again = sum(total, 3);\nconsole.log(again);\n";
const SUM_TEXT_WITH_ERROR = SUM_TEXT + "export const bad: int32 = \"x\";\n";
const SUM_DECLARATION_AND_CALLS = `${SUM_URI} 0:9-0:12; ${SUM_URI} 3:14-3:17; ${SUM_URI} 4:14-4:17`;
const SUM_COMPLETION_ROW = "sum|3|(a: int32, b: int32) => int32";

function inlayParams(
	uri: string,
	startLine: int32,
	endLine: int32,
	endCharacter: int32,
): string {
	return (
		`{"textDocument":{"uri":${lspJsonString(uri)}},"range":{"start":{"line":${startLine},"character":0},"end":{"line":${endLine},"character":${endCharacter}}}}`
	);
}

function highlightRows(r: LspReplay, key: string): string {
	const result = answerResult(r, key);
	if (result.kind != JsonKind.Array) {
		return "no highlights: " + render(result);
	}
	const rows: string[] = [];
	for (const highlight of result.items) {
		rows.push(spanOf(highlight));
	}
	return rows.join("; ");
}

function inlayRows(r: LspReplay, key: string): string {
	const result = answerResult(r, key);
	if (result.kind != JsonKind.Array) {
		return "no hints: " + render(result);
	}
	const rows: string[] = [];
	for (const hint of result.items) {
		const position = hint.getDynamicField("position");
		rows.push(
			position.getDynamicField("line").asInt32(-1) +
				":" +
				position.getDynamicField("character").asInt32(-1) +
				" " +
				scalarText(hint.getDynamicField("label")),
		);
	}
	return rows.join("; ");
}

function listsCompletion(
	what: string,
	r: LspReplay,
	key: string,
	row: string,
): string {
	return completionRows(r, key).includes(row)
		? ""
		: what + ": no completion row " + row;
}

function sumSignature(activeParameter: int32): string {
	return (
		"signatures 1, activeSignature 0, activeParameter " +
		activeParameter +
		", label sum(a: int32, b: int32): int32, parameters [a: int32, b: int32]"
	);
}

function queryHistoryKeepsExactAnswers(): LspScenario {
	const uri = SUM_URI;
	return {
		name: "a function, its calls and an inferred const answer exactly through every query family and real edits",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(uri, SUM_TEXT))]),
			frames([
				request("10", "textDocument/completion", positionParams(uri, 3, 14)),
				request("11", "textDocument/rename", renameParams(uri, 3, 14, "add")),
				request("12", "textDocument/signatureHelp", positionParams(uri, 3, 18)),
				request("13", "textDocument/signatureHelp", positionParams(uri, 3, 21)),
				request(
					"14",
					"textDocument/references",
					referenceParams(uri, 3, 14, true),
				),
				request(
					"15",
					"textDocument/references",
					referenceParams(uri, 0, 9, true),
				),
				request(
					"16",
					"textDocument/references",
					referenceParams(uri, 3, 6, true),
				),
				request("17", "textDocument/rename", renameParams(uri, 4, 18, "grand")),
			]),
			frames([
				request(
					"18",
					"textDocument/documentHighlight",
					positionParams(uri, 3, 6),
				),
			]),
			frames([
				request(
					"19",
					"textDocument/documentHighlight",
					positionParams(uri, 3, 14),
				),
			]),
			frames([
				request("20", "textDocument/inlayHint", inlayParams(uri, 0, 5, 19)),
			]),
			frames([
				request("21", "textDocument/inlayHint", inlayParams(uri, 3, 3, 24)),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(uri, 2, SUM_TEXT_WITH_ERROR),
				),
			]),
			frames([
				notification("textDocument/didChange", changeParams(uri, 3, SUM_TEXT)),
			]),
			frames([
				request(
					"30",
					"textDocument/references",
					referenceParams(uri, 3, 14, true),
				),
				request("31", "textDocument/rename", renameParams(uri, 3, 14, "add")),
				request("32", "textDocument/completion", positionParams(uri, 3, 14)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"diagnostic counts per publish",
					"[0,1,0]",
					publishedCounts(r, uri),
				),
				containsText(
					"publish 1 message",
					NOT_ASSIGNABLE,
					publishedAt(r, uri, 1),
				),
				containsText("publish 1 line", "[6:", publishedAt(r, uri, 1)),
				listsCompletion(
					"completion at the callee",
					r,
					"n:10",
					SUM_COMPLETION_ROW,
				),
				sameText(
					"rename of a call edits the declaration and each call",
					"0:9-0:12 add; 3:14-3:17 add; 4:14-4:17 add",
					renameRows(r, "n:11", uri),
				),
				sameText(
					"signature in the 1st argument",
					sumSignature(0),
					signatureSummary(r, "n:12"),
				),
				sameText(
					"signature in the 2nd argument",
					sumSignature(1),
					signatureSummary(r, "n:13"),
				),
				sameText(
					"references at a call",
					SUM_DECLARATION_AND_CALLS,
					referenceRows(r, "n:14"),
				),
				sameText(
					"references at the declaration",
					SUM_DECLARATION_AND_CALLS,
					referenceRows(r, "n:15"),
				),
				sameText(
					"references of the inferred const",
					`${uri} 3:6-3:11; ${uri} 4:18-4:23`,
					referenceRows(r, "n:16"),
				),
				sameText(
					"rename at a use of the inferred const",
					"3:6-3:11 grand; 4:18-4:23 grand",
					renameRows(r, "n:17", uri),
				),
				sameText(
					"highlight of the inferred const",
					"3:6-3:11; 4:18-4:23",
					highlightRows(r, "n:18"),
				),
				sameText(
					"highlight of the function at a call",
					"0:9-0:12; 3:14-3:17; 4:14-4:17",
					highlightRows(r, "n:19"),
				),
				containsText(
					"inlay hint of the first inferred const",
					"3:11 : int32",
					inlayRows(r, "n:20"),
				),
				containsText(
					"inlay hint of the second inferred const",
					"4:11 : int32",
					inlayRows(r, "n:20"),
				),
				sameText(
					"inlay hints of line 3 alone",
					"3:11 : int32; 3:18 a:; 3:21 b:",
					inlayRows(r, "n:21"),
				),
				sameText(
					"references after the edits",
					SUM_DECLARATION_AND_CALLS,
					referenceRows(r, "n:30"),
				),
				sameText(
					"rename after the edits",
					"0:9-0:12 add; 3:14-3:17 add; 4:14-4:17 add",
					renameRows(r, "n:31", uri),
				),
				listsCompletion(
					"completion after the edits",
					r,
					"n:32",
					SUM_COMPLETION_ROW,
				),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [6, 7, 8],
			probes: [
				{ uri, line: 3, character: 14 },
				{ uri, line: 3, character: 6 },
				{ uri, line: 3, character: 21 },
			],
		},
		project: null,
	};
}

function globalImportClassIdentitySurvivesQueryHistory(): LspScenario {
	const uri = PROJECT_URI + "use.ms";
	const source = SHAPE_USER + "export type Alias = Box;\n";
	const edited = source.replaceAll("new Box(7)", "new Box(8)");
	return {
		name: "a global-import class stays its importer's class after completion, rename and a real edit",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(uri, source))]),
			frames([
				request("10", "textDocument/completion", positionParams(uri, 1, 16)),
				request(
					"11",
					"textDocument/rename",
					renameParams(uri, 1, 16, "lspRenamed"),
				),
				request("12", "textDocument/completion", positionParams(uri, 1, 9)),
				request("13", "textDocument/completion", positionParams(uri, 4, 20)),
			]),
			frames([
				notification("textDocument/didChange", changeParams(uri, 2, edited)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				listsCompletion("alias RHS offers its class", r, "n:13", "Box|7|Box"),
				sameText(
					"alias RHS excludes the factory",
					"false",
					"" + completionLabels(r, "n:13").includes("mkBox"),
				),
				listsCompletion(
					"typed initializer offers its factory",
					r,
					"n:10",
					"mkBox|3|() => Box",
				),
				listsCompletion(
					"type annotation offers its class",
					r,
					"n:12",
					"Box|7|Box",
				),
				sameText(
					"type annotation excludes the factory",
					"false",
					"" + completionLabels(r, "n:12").includes("mkBox"),
				),
				sameText(
					"use.ms diagnostic counts per publish",
					"[0,0]",
					publishedCounts(r, uri),
				),
				sameText("use.ms last publish", "[]", lastPublished(r, uri)),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [2, 3],
			probes: [{ uri, line: 1, character: 16 }, { uri, line: 1, character: 9 }],
		},
		project: MAKERS_PROJECT,
	};
}

function entryEditsMoveTheNavigationUniverse(): LspScenario {
	return {
		name: "an entry edit that drops an unopened importer drops it from references and rename, and undo restores it",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(NAV_LIB, NAV_LIB_TEXT)),
			]),
			navRequests(10),
			frames([
				notification("textDocument/didOpen", openParams(NAV_APP, NAV_APP_TEXT)),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(NAV_APP, 2, NAV_APP_WITHOUT_PLAIN),
				),
			]),
			navRequests(20),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(NAV_APP, 3, NAV_APP_TEXT),
				),
			]),
			navRequests(30),
		],
		check: (r: LspReplay) =>
			firstFailure([
				navAnswers(r, "before the edit", 10, true),
				navAnswers(r, "with the importer disconnected", 20, false),
				navAnswers(r, "after the undo", 30, true),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: navProject(),
	};
}

function closingAnOverlayRestoresDiskMembers(): LspScenario {
	const dep = PROJECT_URI + "close/dep.ms";
	const user = PROJECT_URI + "close/user.ms";
	const saved =
		"export interface Box { saved: int32; }\nexport const box: Box = { saved: 1 };\n";
	const unsaved = saved
		.replace("saved: int32", "unsaved: int32")
		.replace("saved: 1", "unsaved: 1");
	const member = "import { box } from \"./dep\";\nbox.\n";
	const prefixed = "import { box } from \"./dep\";\nbox.sa\n";
	return {
		name: "completion after closing an unsaved dependency lists the disk members, not the overlay's",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(user, member)),
				notification("textDocument/didOpen", openParams(dep, saved)),
			]),
			frames([
				notification("textDocument/didChange", changeParams(dep, 2, unsaved)),
			]),
			frames([
				request("10", "textDocument/completion", positionParams(user, 1, 4)),
			]),
			frames([
				notification(
					"textDocument/didClose",
					`{"textDocument":{"uri":${lspJsonString(dep)}}}`,
				),
			]),
			frames([
				request("11", "textDocument/completion", positionParams(user, 1, 4)),
			]),
			frames([
				notification("textDocument/didChange", changeParams(user, 2, prefixed)),
			]),
			frames([
				request("12", "textDocument/completion", positionParams(user, 1, 6)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameRows(
					"members of the unsaved overlay",
					["hash|2|() => int64", "unsaved|5|int32"],
					completionRows(r, "n:10"),
				),
				sameRows(
					"members after the close",
					["hash|2|() => int64", "saved|5|int32"],
					completionRows(r, "n:11"),
				),
				lacksText(
					"the overlay member after the close",
					"unsaved",
					completionRows(r, "n:11").join(", "),
				),
				sameRows(
					"members matching the prefix sa after the close",
					["saved|5|int32"],
					completionRows(r, "n:12"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [7],
			probes: [
				{ uri: user, line: 1, character: 1 },
				{ uri: user, line: 1, character: 6 },
			],
			publications: [{ afterDrain: 4, uri: dep }],
		},
		project: [
			{
				path: "close/build.ms",
				text: "const config = { entry: \"./user\" };\nexport default config;\n",
			},
			{ path: "close/dep.ms", text: saved },
			{ path: "close/user.ms", text: member },
		],
	};
}

const COMMENTED_ENUM_SOURCE =
	"// enum Color { Blue } is documented below\nenum Color {\n\tRed,\n\tBlue,\n}\nconst c = Color.Blue;\n";

function enumMemberDefinitionIsTheMembersDeclaration(): LspScenario {
	const uri = "file:///lspwire/enumdef.ms";
	return {
		name: "go to definition of an enum member lands on the member, not on text spelled like the enum",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification(
					"textDocument/didOpen",
					openParams(uri, COMMENTED_ENUM_SOURCE),
				),
			]),
			frames([
				request("10", "textDocument/definition", positionParams(uri, 5, 17)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"definition of Color.Blue",
					"3:1-3:5",
					definitionSpan(r, "n:10"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

const TOKENS_SOURCE =
	"class Box {\n\tv: int32;\n\tconstructor(v: int32) {\n\t\tthis.v = v;\n\t}\n}\nfunction add(a: int32): int32 {\n\tconst k = 2;\n\treturn a + k;\n}\n";

const TOKENS_URI = "file:///lspwire/tokens.ms";
const TOKENS_ROWS = [
	"0:6+3 class declaration",
	"1:1+1 property declaration",
	"2:13+1 parameter declaration",
	"3:7+1 property",
	"3:11+1 parameter",
	"6:9+3 function declaration",
	"6:13+1 parameter declaration",
	"7:7+1 variable declaration+readonly",
	"8:8+1 parameter",
	"8:12+1 variable readonly",
];

function tokensScenario(
	name: string,
	check: (r: LspReplay) => string,
): LspScenario {
	return {
		name,
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification(
					"textDocument/didOpen",
					openParams(TOKENS_URI, TOKENS_SOURCE),
				),
			]),
			frames([
				request(
					"10",
					"textDocument/semanticTokens/full",
					`{"textDocument":{"uri":${lspJsonString(TOKENS_URI)}}}`,
				),
			]),
		],
		check,
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function semanticTokensClassifyReadsAndDeclarations(): LspScenario {
	return tokensScenario(
		"semantic tokens classify every declaration and read of a class, field, function, parameter and const",
		(r: LspReplay) => sameRows("tokens", TOKENS_ROWS, semanticRows(r, "n:10")),
	);
}

function insignificantEditsKeepAnswers(): LspScenario {
	const uri = "file:///lspwire/insignificant.ms";
	const text = BAD_VALUE + "\nexport const w = value;\n";
	const asked = (id: string) =>
		request(id, "textDocument/hover", positionParams(uri, 1, 17));
	const diagnostics = "[0:28-0:29 1 " + lspJsonString(NOT_ASSIGNABLE) + "]";
	const hover = "```metascript\nconst value: int32\n``` @ 1:17-1:22";
	return {
		name: "a whitespace-only and a comment-only edit republish the same diagnostics and keep hover",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, text)),
				asked("10"),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(uri, 2, text + "   \n"),
				),
				asked("11"),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(uri, 3, text + "// note\n"),
				),
				asked("12"),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"diagnostic counts per publish",
					"[1,1,1]",
					publishedCounts(r, uri),
				),
				sameText("publish 0", diagnostics, publishedAt(r, uri, 0)),
				sameText(
					"publish after the whitespace edit",
					diagnostics,
					publishedAt(r, uri, 1),
				),
				sameText(
					"publish after the comment edit",
					diagnostics,
					publishedAt(r, uri, 2),
				),
				sameText("hover before the edits", hover, hoverSummary(r, "n:10")),
				sameText(
					"hover after the whitespace edit",
					hover,
					hoverSummary(r, "n:11"),
				),
				sameText(
					"hover after the comment edit",
					hover,
					hoverSummary(r, "n:12"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [1, 2, 3],
			probes: [
				{ uri, line: 1, character: 17 },
				{ uri, line: 0, character: 13 },
			],
		},
		project: null,
	};
}

function rewiredImportsFollowEdits(): LspScenario {
	const left = PROJECT_URI + "rewire/left.ms";
	const right = PROJECT_URI + "rewire/right.ms";
	const user = PROJECT_URI + "rewire/user.ms";
	const good = "export const value: int32 = 1;\n";
	const bad = "export const value: string = \"wrong\";\n";
	const fromLeft =
		"import { value } from \"./left\";\nconst answer: int32 = value;\n";
	const fromRight = fromLeft.replaceAll("./left", "./right");
	return {
		name: "a rewired import follows dependency edits through undo and redo",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(left, good))]),
			frames([notification("textDocument/didOpen", openParams(right, bad))]),
			frames([
				notification("textDocument/didOpen", openParams(user, fromLeft)),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(user, 2, fromRight),
				),
			]),
			frames([
				notification("textDocument/didChange", changeParams(left, 2, bad)),
			]),
			frames([
				notification("textDocument/didChange", changeParams(user, 3, fromLeft)),
			]),
			frames([
				notification("textDocument/didChange", changeParams(left, 3, good)),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(user, 4, fromRight),
				),
			]),
		],
		check: (r: LspReplay) =>
			sameText(
				"the final importer diagnoses the right module",
				"1",
				finalDiagnosticCount(r, user),
			),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [3, 4, 5, 6, 7, 8],
			probes: [{ uri: user, line: 1, character: 23 }],
		},
		project: [
			{ path: "rewire/left.ms", text: good },
			{ path: "rewire/right.ms", text: bad },
			{ path: "rewire/user.ms", text: fromLeft },
		],
	};
}

function closingAnOverlayRestoresDisk(): LspScenario {
	const dep = PROJECT_URI + "overlay/dep.ms";
	const user = PROJECT_URI + "overlay/user.ms";
	const disk = "export const value: int32 = 1;\n";
	const overlay = "export const value: string = \"wrong\";\n";
	const source =
		"import { value } from \"./dep\";\nconst answer: int32 = value;\n";
	return {
		name: "closing an unsaved dependency restores disk text after a differential checkpoint",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(user, source))]),
			frames([notification("textDocument/didOpen", openParams(dep, disk))]),
			frames([
				notification("textDocument/didChange", changeParams(dep, 2, overlay)),
			]),
			frames([
				notification(
					"textDocument/didClose",
					`{"textDocument":{"uri":${lspJsonString(dep)}}}`,
				),
			]),
		],
		check: (r: LspReplay) =>
			sameText(
				"the importer returns to its disk dependency",
				"0",
				finalDiagnosticCount(r, user),
			),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [3, 4],
			probes: [{ uri: user, line: 1, character: 23 }],
			publications: [{ afterDrain: 4, uri: user }],
		},
		project: [
			{ path: "overlay/dep.ms", text: disk },
			{ path: "overlay/user.ms", text: source },
		],
	};
}

function closingAnUnsavedPreferredModuleFallsBack(empty: boolean): LspScenario {
	const preferred = PROJECT_URI + "fallback/a.ms";
	const user = PROJECT_URI + "fallback/use.ms";
	const unsaved = empty ? "" : "export const v: int32 = 1;\n";
	const source = "import { v } from \"./a\";\nconst s: string = v;\n";
	return {
		name: `closing an unsaved ${empty ? "empty " : ""}module an import prefers gives the import to the module on disk after it`,
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(preferred, unsaved))]),
			frames([notification("textDocument/didOpen", openParams(user, source))]),
			frames([
				notification(
					"textDocument/didClose",
					`{"textDocument":{"uri":${lspJsonString(preferred)}}}`,
				),
			]),
		],
		check: (r: LspReplay) =>
			sameText(
				"the importer reads fallback/a/index.ms",
				"0",
				finalDiagnosticCount(r, user),
			),
		checkAnyBatching: null,
		checkpoints: {
			afterDrains: [2, 3],
			probes: [{ uri: user, line: 1, character: 18 }],
			publications: [{ afterDrain: 3, uri: user }],
		},
		project: [
			{ path: "fallback/a/index.ms", text: "export const v: string = \"fallback\";\n" },
			{ path: "fallback/use.ms", text: source },
		],
	};
}

export function scenarioSlug(name: string): string {
	let out = "";
	for (let i = 0; i < name.byteLength; i++) {
		const b = name.byteAt(i);
		const keep =
			(b >= 97 && b <= 122) || (b >= 65 && b <= 90) || (b >= 48 && b <= 57);
		if (keep) {
			out += name.byteSlice(i, i + 1);
		} else if (!out.endsWith("-")) {
			out += "-";
		}
	}
	return out;
}

function unicodeLinePositions(): LspScenario {
	const separators = ["\n", "\r\n", "\r", "\u2028", "\u2029"];
	const prefix = "const glyph = \"😀\";";
	const drains: string[][] = [initializeDrain()];
	const probes: LspProbe[] = [];
	for (let i = 0; i < separators.length; i += 1) {
		const uri = PROJECT_URI + "unicode/" + i + ".ms";
		const source = prefix + separators[i] + "const target = glyph;";
		const line = i >= 3 ? 0 : 1;
		const character = i >= 3 ? 36 : 16;
		const id = 100 + i * 10;
		const doc = `{"textDocument":{"uri":${lspJsonString(uri)}}}`;
		drains.push(
			frames([
				notification("textDocument/didOpen", openParams(uri, source)),
				request(
					"" + id,
					"textDocument/hover",
					positionParams(uri, line, character),
				),
				request(
					"" + (id + 1),
					"textDocument/definition",
					positionParams(uri, line, character),
				),
				request(
					"" + (id + 2),
					"textDocument/rename",
					renameParams(uri, line, character, "face"),
				),
				request("" + (id + 3), "textDocument/semanticTokens/full", doc),
				request("" + (id + 4), "textDocument/documentSymbol", doc),
			]),
		);
		probes.push({ uri, line, character });
	}
	const changes: string[] = [];
	for (let i = 0; i < separators.length; i += 1) {
		changes.push(
			notification(
				"textDocument/didChange",
				changeParams(
					PROJECT_URI + "unicode/" + i + ".ms",
					2,
					prefix + separators[i] + "const target = missing;",
				),
			),
		);
	}
	drains.push(frames(changes));
	drains.push(
		frames([request("2", "shutdown", "null"), notification("exit", "null")]),
	);
	return {
		name: "compiler Unicode lines project to client UTF-16 lines in both directions",
		batching: "any",
		drains,
		check: (r: LspReplay) => {
			for (let i = 0; i < separators.length; i += 1) {
				const uri = PROJECT_URI + "unicode/" + i + ".ms";
				const line = i >= 3 ? 0 : 1;
				const column = i >= 3 ? 35 : 15;
				const declaration = i >= 3 ? 26 : 6;
				const key = "n:" + (100 + i * 10);
				const all = published(r, uri);
				const diagnostic =
					all.length > 0 ? all[all.length - 1].at(0) : jsonNull();
				const failure = firstFailure([
					sameText(
						"hover " + i,
						`${line}:${column}-${line}:${column + 5}`,
						spanOf(answerResult(r, key)),
					),
					sameText(
						"definition " + i,
						"0:6-0:11",
						definitionSpan(r, "n:" + (101 + i * 10)),
					),
					sameText(
						"rename " + i,
						`0:6-0:11 face; ${line}:${column}-${line}:${column + 5} face`,
						renameRows(r, "n:" + (102 + i * 10), uri),
					),
					sameRows(
						"tokens " + i,
						[
							"0:6+5 variable declaration+readonly",
							`${line}:${declaration}+6 variable declaration+readonly`,
							`${line}:${column}+5 variable readonly`,
						],
						semanticRows(r, "n:" + (103 + i * 10)),
					),
					sameText(
						"document symbol " + i,
						"" + line,
						field(
							answerResult(r, "n:" + (104 + i * 10)).at(1),
							"range.start.line",
						),
					),
					sameText(
						"diagnostic " + i,
						`${line}:${column}-${line}:${column + 1}`,
						spanOf(diagnostic),
					),
				]);
				if (failure != "") {
					return failure;
				}
			}
			return "";
		},
		checkAnyBatching: null,
		checkpoints: { afterDrains: [5, 6], probes },
		project: null,
	};
}

const MEMBERS_OF_POINT = ["hash|2|() => int64", "x|5|int32", "y|5|int32"];

function completionAfterWideText(): LspScenario {
	const header =
		"interface Point {\n\tx: int32;\n\ty: int32;\n}\nconst p: Point = { x: 1, y: 2 };\n";
	const sources = [
		header + "const s = \"ab\"; const t = p.",
		header + "const s = \"é😀\"; const t = p.",
		header + "const s = \"😀😀\"; const t = p.",
	];
	const characters = [28, 29, 30];
	const opens: string[] = [];
	const asks: string[] = [];
	for (let i = 0; i < sources.length; i += 1) {
		const uri = "file:///lspwire/wide" + i + ".ms";
		opens.push(
			notification("textDocument/didOpen", openParams(uri, sources[i])),
		);
		asks.push(
			request(
				"" + (10 + i),
				"textDocument/completion",
				positionParams(uri, 5, characters[i]),
			),
		);
	}
	return {
		name: "member completion after non-ASCII text on the same line reads the UTF-16 column",
		batching: "any",
		drains: [initializeDrain(), frames(opens), frames(asks)],
		check: (r: LspReplay) =>
			firstFailure([
				sameRows(
					"p. after ASCII text",
					MEMBERS_OF_POINT,
					completionRows(r, "n:10"),
				),
				sameRows(
					"p. after a 2-byte character and a surrogate pair",
					MEMBERS_OF_POINT,
					completionRows(r, "n:11"),
				),
				sameRows(
					"p. after two surrogate pairs",
					MEMBERS_OF_POINT,
					completionRows(r, "n:12"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

const CACHE_SOURCE =
	"const abc = 1;\nconst o = { abx: 1 };\nconst q = a; const w = o.a;\n";

function completionLabels(r: LspReplay, key: string): string {
	const labels: string[] = [];
	for (const row of completionRows(r, key)) {
		labels.push(row.split("|")[0]);
	}
	return "[" + labels.join(", ") + "]";
}

function completionCacheKeepsItsKind(): LspScenario {
	const identifierFirst = "file:///lspwire/cacheA.ms";
	const memberFirst = "file:///lspwire/cacheB.ms";
	return {
		name: "a cached identifier completion does not answer a member completion on the same line, nor the reverse",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification(
					"textDocument/didOpen",
					openParams(identifierFirst, CACHE_SOURCE),
				),
				notification(
					"textDocument/didOpen",
					openParams(memberFirst, CACHE_SOURCE),
				),
			]),
			frames([
				request(
					"10",
					"textDocument/completion",
					positionParams(identifierFirst, 2, 11),
				),
				request(
					"11",
					"textDocument/completion",
					positionParams(identifierFirst, 2, 26),
				),
				request(
					"12",
					"textDocument/completion",
					positionParams(memberFirst, 2, 26),
				),
				request(
					"13",
					"textDocument/completion",
					positionParams(memberFirst, 2, 11),
				),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				containsText(
					"= a| lists identifiers",
					"abc",
					completionLabels(r, "n:10"),
				),
				lacksText("= a| lists no member", "abx", completionLabels(r, "n:10")),
				containsText(
					"o.a| after = a| lists the member",
					"abx",
					completionLabels(r, "n:11"),
				),
				lacksText(
					"o.a| after = a| lists no identifier",
					"abc",
					completionLabels(r, "n:11"),
				),
				containsText(
					"o.a| first lists the member",
					"abx",
					completionLabels(r, "n:12"),
				),
				lacksText(
					"o.a| first lists no identifier",
					"abc",
					completionLabels(r, "n:12"),
				),
				containsText(
					"= a| after o.a| lists identifiers",
					"abc",
					completionLabels(r, "n:13"),
				),
				lacksText(
					"= a| after o.a| lists no member",
					"abx",
					completionLabels(r, "n:13"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function unknownMethodAnswersMethodNotFound(): LspScenario {
	const uri = "file:///lspwire/unknownmethod.ms";
	return {
		name: "an unknown request answers MethodNotFound and an unknown notification is dropped",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				request("7", "workspace/unheardOf", "{}"),
				notification("workspace/unheardOf", "{}"),
				request("\"s8\"", "$/unheardOf", "{}"),
				request("9", "textDocument/hover", positionParams(uri, 0, 0)),
			]),
			frames([request("10", "shutdown", "null"), notification("exit", "null")]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"n:7 error.code",
					"-32601",
					answerField(r, "n:7", "error.code"),
				),
				sameText(
					"s8 error.code",
					"-32601",
					answerField(r, "s:s8", "error.code"),
				),
				sameText("n:9 result", "null", answerField(r, "n:9", "result")),
				sameCount("messages", 5, r.messages.length),
				sameCount("exit code", 0, r.exitCode),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function requestsBeforeInitializeAreRefused(): LspScenario {
	const uri = "file:///lspwire/beforeinit.ms";
	return {
		name: "a request before initialize answers ServerNotInitialized and does not end the session",
		batching: "any",
		drains: [
			frames([
				request("5", "textDocument/hover", positionParams(uri, 0, 6)),
				request("6", "shutdown", "null"),
			]),
			initializeDrain(),
			frames([request("7", "textDocument/hover", positionParams(uri, 0, 13))]),
			frames([request("8", "shutdown", "null"), notification("exit", "null")]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"n:5 error.code",
					"-32002",
					answerField(r, "n:5", "error.code"),
				),
				sameText(
					"n:6 error.code",
					"-32002",
					answerField(r, "n:6", "error.code"),
				),
				sameText(
					"n:7 result: the early shutdown did not end the session",
					"null",
					answerField(r, "n:7", "result"),
				),
				sameText("n:8 result", "null", answerField(r, "n:8", "result")),
				sameCount("exit code", 0, r.exitCode),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function closedDocumentIsNotRepublished(): LspScenario {
	const closed = "file:///lspwire/closedafteredit.ms";
	const kept = "file:///lspwire/keptafteredit.ms";
	return {
		name: "an edit followed by a close in one drain publishes nothing more for the closed document",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(closed, GOOD_VALUE)),
				notification("textDocument/didOpen", openParams(kept, GOOD_VALUE)),
			]),
			frames([
				notification(
					"textDocument/didChange",
					changeParams(closed, 2, BAD_VALUE),
				),
				notification(
					"textDocument/didChange",
					changeParams(kept, 2, BAD_VALUE),
				),
				notification(
					"textDocument/didClose",
					`{"textDocument":{"uri":${lspJsonString(closed)}}}`,
				),
			]),
			frames([request("9", "shutdown", "null"), notification("exit", "null")]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"closed document diagnostic counts per publish",
					"[0,0]",
					publishedCounts(r, closed),
				),
				sameText(
					"open document diagnostic counts per publish",
					"[0,1]",
					publishedCounts(r, kept),
				),
				sameCount("exit code", 0, r.exitCode),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function twoChanges(uri: string, first: string, last: string): string {
	return (
		`{"textDocument":{"uri":${lspJsonString(uri)},"version":2},"contentChanges":[{"text":${lspJsonString(first)}},{"text":${lspJsonString(last)}}]}`
	);
}

function lastContentChangeWins(): LspScenario {
	const goodLast = "file:///lspwire/goodlast.ms";
	const badLast = "file:///lspwire/badlast.ms";
	return {
		name: "a didChange with several content changes takes the last text",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(goodLast, GOOD_VALUE)),
				notification("textDocument/didOpen", openParams(badLast, GOOD_VALUE)),
			]),
			frames([
				notification(
					"textDocument/didChange",
					twoChanges(goodLast, BAD_VALUE, GOOD_VALUE),
				),
				notification(
					"textDocument/didChange",
					twoChanges(badLast, GOOD_VALUE, BAD_VALUE),
				),
			]),
			frames([request("9", "shutdown", "null"), notification("exit", "null")]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"diagnostic count after good-last",
					"0",
					finalDiagnosticCount(r, goodLast),
				),
				sameText(
					"diagnostic count after bad-last",
					"1",
					finalDiagnosticCount(r, badLast),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

const COMMAS_SOURCE =
	CALLS_SOURCE +
	"const a = clamp(5, 12, 9);\nconst b = clamp(5, /* x, y */ 12, 9);\n";

function signatureHelpCountsCommas(): LspScenario {
	const uri = "file:///lspwire/commas.ms";
	return {
		name: "signature help counts the commas before the cursor, and none after the closing parenthesis",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([
				notification("textDocument/didOpen", openParams(uri, COMMAS_SOURCE)),
			]),
			frames([
				request("10", "textDocument/signatureHelp", positionParams(uri, 5, 17)),
				request("11", "textDocument/signatureHelp", positionParams(uri, 5, 21)),
				request("12", "textDocument/signatureHelp", positionParams(uri, 5, 24)),
				request("13", "textDocument/signatureHelp", positionParams(uri, 5, 25)),
				request("14", "textDocument/signatureHelp", positionParams(uri, 6, 32)),
				request("15", "textDocument/signatureHelp", positionParams(uri, 4, 30)),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"5| is the 1st argument",
					clampSignature(0),
					signatureSummary(r, "n:10"),
				),
				sameText(
					"12| is the 2nd argument",
					clampSignature(1),
					signatureSummary(r, "n:11"),
				),
				sameText(
					"9| is the 3rd argument",
					clampSignature(2),
					signatureSummary(r, "n:12"),
				),
				sameText(
					"after the closing parenthesis",
					"null",
					answerField(r, "n:13", "result"),
				),
				sameText(
					"a comma in a comment is not a separator",
					clampSignature(1),
					signatureSummary(r, "n:14"),
				),
				sameText(
					"after a nested call closing parenthesis, before the outer comma",
					clampSignature(0),
					signatureSummary(r, "n:15"),
				),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

const PARAMS_SOURCE = "const a = 1;  \nconst b: int32 = \"x\";\n";

function codeActionRows(r: LspReplay, key: string): string {
	const result = answerResult(r, key);
	if (result.kind != JsonKind.Array) {
		return "not a code action list: " + render(result);
	}
	const rows: string[] = [];
	for (const action of result.items) {
		const title = scalarText(action.getDynamicField("title"));
		const changes = action.getDynamicField("edit").getDynamicField("changes");
		if (changes.kind != JsonKind.Object) {
			rows.push(title + " without changes");
			continue;
		}
		for (const edits of changes.values) {
			if (edits.kind != JsonKind.Array) {
				rows.push(title + " edits " + render(edits));
				continue;
			}
			for (const edit of edits.items) {
				rows.push(`${title} ${spanOf(edit)} ${field(edit, "newText")}`);
			}
		}
	}
	return "[" + rows.join("; ") + "]";
}

// Neovim 0.11.6 sent `context`, whose diagnostics carry ranges of their own, before `range` in
// 6 of 12 sessions (its key order follows a Lua table); a visual selection from line 0 down to
// line 1 sends the diagnostics of line 1.
function codeActionReadsItsOwnRange(): LspScenario {
	const uri = "file:///lspwire/params/action.ms";
	const doc = `"textDocument":{"uri":${lspJsonString(uri)}}`;
	const range = `"range":{"start":{"line":0,"character":0},"end":{"line":1,"character":5}}`;
	const diagnostic = `{"range":{"start":{"line":1,"character":17},"end":{"line":1,"character":20}},"severity":1,"source":"metascript","message":${lspJsonString(NOT_ASSIGNABLE)}}`;
	const context = `"context":{"triggerKind":1,"diagnostics":[${diagnostic}]}`;
	const fix = `[Fix: Remove trailing whitespace 0:0-0:14 "const a = 1;"]`;
	return {
		name: "a code action reads its own range when the context's diagnostics come first",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(uri, PARAMS_SOURCE))]),
			frames([
				request("10", "textDocument/codeAction", `{${doc},${range},${context}}`),
				request("11", "textDocument/codeAction", `{${doc},${context},${range}}`),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText("range before context", fix, codeActionRows(r, "n:10")),
				sameText("context before range", fix, codeActionRows(r, "n:11")),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function spacedParamsReadAsCompactOnes(): LspScenario {
	const uri = "file:///lspwire/params/spaced.ms";
	const spaced = `{"textDocument" : {"uri" : ${lspJsonString(uri)}} , "position" : {"line" : 0 , "character" : 6}}`;
	return {
		name: "params spaced around their colons read as compact params do",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(uri, PARAMS_SOURCE))]),
			frames([
				request("10", "textDocument/hover", positionParams(uri, 0, 6)),
				request("11", "textDocument/hover", spaced),
			]),
		],
		check: (r: LspReplay) =>
			firstFailure([
				sameText(
					"compact hover",
					"```metascript\nconst a: int32\n``` @ 0:6-0:7",
					hoverSummary(r, "n:10"),
				),
				sameText("spaced hover", hoverSummary(r, "n:10"), hoverSummary(r, "n:11")),
			]),
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

function paramsThatDoNotDecodeAreRefused(): LspScenario {
	const uri = "file:///lspwire/params/refused.ms";
	const doc = `"textDocument":{"uri":${lspJsonString(uri)}}`;
	const at = `"position":{"line":0,"character":6}`;
	const refused: string[][] = [
		["20", "textDocument/hover", `{${doc}}`],
		["21", "textDocument/hover", `{${doc},"context":{${at}}}`],
		["22", "textDocument/hover", `{${doc},"position":{"line":"0","character":6}}`],
		["23", "textDocument/hover", `{${doc},"position":{"line":0,"character":-1}}`],
		["24", "textDocument/codeAction", `{${doc},"context":{"diagnostics":[]}}`],
		["25", "textDocument/rename", `{${doc},${at},"newName":7}`],
		["26", "textDocument/onTypeFormatting", `{${doc},${at},"options":{"tabSize":4,"insertSpaces":false}}`],
		["27", "completionItem/resolve", `{"label":"a","data":{"k":1}}`],
	];
	const bodies = [
		notification(
			"textDocument/didChange",
			`{"textDocument":{"uri":${lspJsonString(uri)},"version":2},"contentChanges":[{"text":5}]}`,
		),
		request("10", "textDocument/hover", positionParams(uri, 0, 6)),
	];
	for (const row of refused) bodies.push(request(row[0], row[1], row[2]));
	const sameTextPublishesOnce = notification("textDocument/didChange", changeParams(uri, 3, PARAMS_SOURCE));
	bodies.push(sameTextPublishesOnce);
	return {
		name: "a request whose params lack or mistype a field it reads answers InvalidParams, a notification's changes nothing",
		batching: "any",
		drains: [
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(uri, PARAMS_SOURCE))]),
			frames(bodies),
		],
		check: (r: LspReplay) => {
			const failures = [
				sameText(
					"hover after the mistyped didChange",
					"```metascript\nconst a: int32\n``` @ 0:6-0:7",
					hoverSummary(r, "n:10"),
				),
			];
			for (const row of refused) {
				failures.push(sameText(
					`${row[1]} ${row[2]}`,
					"-32602",
					answerField(r, "n:" + row[0], "error.code"),
				));
			}
			return firstFailure(failures);
		},
		checkAnyBatching: null,
		checkpoints: null,
		project: null,
	};
}

export function lspScenarios(): LspScenario[] {
	return [
		openWithErrorThenFix(),
		multibyteContentLength(),
		twoEditsOneDrain(),
		twoEditsTwoDrains(),
		requestBetweenEdits(),
		supersededAndCoalesced(),
		idsComeBackExactly(),
		shutdownWaitsForExit(),
		afterShutdown(),
		exitAfterShutdown(),
		exitWithoutShutdown(),
		closedBeforeExit(),
		bodyCutShort(),
		headerCutShort(),
		cancelledInDrain(),
		positionEditsShiftRanges(),
		dependencyEditsRecheckDependent(),
		cancelledWorkDoesNotPoison(),
		unusedImportWarnsInEditorAndBatch(),
		buildConfigReachesEditor(),
		twoProjectsKeepTheirConfig(),
		sharedDepResolvesPerProject(),
		globalImportMacroExpands(),
		macroPassesMetaNode(false),
		macroPassesMetaNode(true),
		globalImportSharesClassIdentity(),
		globalImportSharesMacroModuleIdentity(),
		globalImportEditReachesItsUsers(),
		globalImportClosureSeesNoGlobals(),
		globalImportsSeenInOrder(),
		genericReadsItsModuleConst(),
		genericFromMacroImporterReadsItsImports(false),
		genericFromMacroImporterReadsItsImports(true),
		modulePassSurvivesProjectSwitch(),
		signatureHelpFollowsTheArgument(),
		signatureHelpAfterNestedCall(),
		memberCompletionKinds(),
		scopeCompletionTiers(),
		genericAndOptionalCompletion(),
		hoverShowsDeclarations(),
		hoverInsideToken(),
		hoverShowsTheFieldDocAtItsUses(),
		positionsBuiltByAMacroAnswerNothing(),
		hoverShowsTheTypeAnotherModuleReturns(),
		openOverAModulesGenericAlias(),
		hoverDocFollowsTheSymbol(),
		signatureHelpFollowsTheCalleeSymbol(),
		referencesFollowTheImportedSymbol(),
		referencesHonorDeclarationContext(),
		renameEditsEachCallOnce(),
		configuredEntryFixesTheNavigationUniverse(),
		entryEditsMoveTheNavigationUniverse(),
		enumMemberDefinitionIsTheMembersDeclaration(),
		renameFollowsTheBindingOfAnImport(),
		insignificantEditsKeepAnswers(),
		outlineTracksSourceRenameAndUndo(),
		semanticTokensClassifyReadsAndDeclarations(),
		rewiredImportsFollowEdits(),
		closingAnOverlayRestoresDisk(),
		unicodeLinePositions(),
		completionAfterWideText(),
		completionCacheKeepsItsKind(),
		unknownMethodAnswersMethodNotFound(),
		requestsBeforeInitializeAreRefused(),
		closedDocumentIsNotRepublished(),
		lastContentChangeWins(),
		signatureHelpCountsCommas(),
		queryHistoryKeepsExactAnswers(),
		globalImportClassIdentitySurvivesQueryHistory(),
		closingAnOverlayRestoresDiskMembers(),
		closingAnUnsavedPreferredModuleFallsBack(false),
		closingAnUnsavedPreferredModuleFallsBack(true),
		codeActionReadsItsOwnRange(),
		spacedParamsReadAsCompactOnes(),
		paramsThatDoNotDecodeAreRefused(),
	];
}

export function lspScenarioByName(name: string): Result<LspScenario, string> {
	for (const scenario of lspScenarios()) {
		if (scenario.name == name) {
			return Result.ok(scenario);
		}
	}
	return Result.err("no LSP scenario named " + lspJsonString(name));
}
