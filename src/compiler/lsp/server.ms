// LSP Server — Main loop with request queue, state management
//
// Reads JSON-RPC from a transport, drains buffered messages, coalesces
// auto-fired requests, dispatches to handlers, writes responses.

import {
	lspParseContentLength, lspFormatMessage, lspUriToPath, lspPathToUri,
	lspJsonString, lspIdOf, lspErrorResponse, lspJsonOf,
} from "./protocol";
import { parseJson } from "std/serialize/json/parser";
import { JsonKind, JsonValue } from "std/serialize/json/types";
import { TransAmDb, createTransAmDb, dbEnsurePrelude, dbSetStdPath, dbSetResolverConfig, dbSetGlobalImports, dbSetFileText, dbStats, dbSettle, getFileId, dbTypeCheck } from "../transam/index";
import { TaQueryKind } from "../transam/revision";
import { extraGlobalImports, extraGlobalImportOrigin } from "../../checker/prelude";
import { findProjectRoot } from "../../utils/path";
import { ensureDir, mkdir, realpath, writeFile, removeAll } from "std/fs";
import { normalize } from "std/fs/path";
import { registrySrcPath } from "../package/cache";
import { newCliOptions, applyProjectConfig } from "../options";
import { buildResolverConfig, installModuleNameRoots } from "../compile";
import { resetCancel } from "../transam/cancel";
import { HostRoutines, createHostRoutines } from "../../raiser/hostRegistry";
import { CompletionCache, createCompletionCache, clearCompletionCache, markDependentsStale, markDocumentOpen, markDocumentClosed, lspInvalidParams } from "./handlers/shared";
import { buildTransitiveDiagnosticsWire } from "./handlers/diagnostics";
import { completionResolvePath, completionDataOf } from "./handlers/completion";
import { projectUniverse, entryRoots } from "./projectUniverse";

import {
	lspDispatch, publishPendingDiagnostics,
	clientSupportsWatchedFileRegistration, decodeInitializeParams, LspInitializeParams, watchedFilesRegistration, checkDependentsUnlessStopped,
} from "./handlers/lifecycle";
import { writeStderr, stdinDisableBuffering } from "std/io";
import {
	LspTransport, FrameEnd, lspReadFrame, lspSplitFrames, stdioTransport, memoryTransport, createMemoryWire, createLateInputWire,
} from "./transport";
import {
	LspReplay,
	lspTranscript,
	lspScenarioByName,
	materialiseProject,
	replaceInFrames,
	projectUri,
	scenarioSlug,
	PROJECT_URI,
	frames, request, notification, initializeDrain, openParams, changeParams, positionParams, idKey, hasKey,
} from "./replayScenarios";
import { getDynamicField, at, length, asString, asInt32 } from "std/serialize/json/accessors";
import { jsonNull } from "std/serialize/json/builder";
import { resolveRuntimeDir, tmpDir } from "../../utils/path";


// ===== Server State =====

export class LspServerState {
	initialized: boolean;
	shutdownRequested: boolean;
	watchFilesThroughClient: boolean;
	db: TransAmDb;
	root: string;
	dbs: Map<string, TransAmDb>;
	entries: Map<string, Result<string, string>>;
	completionCache: CompletionCache;
	inputPending: (() => boolean) | null;
	inputClosed: boolean;
	yieldToInput: boolean;
	routines: HostRoutines;
}

export function createServerState(loopLimit: int64 = 0): LspServerState {
	const routines = createHostRoutines();
	routines.loopLimit = loopLimit;
	const db = createTransAmDb();
	db.routines = routines;
	return {
		initialized: false,
		shutdownRequested: false,
		watchFilesThroughClient: false,
		db,
		root: "",
		dbs: new Map<string, TransAmDb>(),
		entries: new Map<string, Result<string, string>>(),
		completionCache: createCompletionCache(),
		inputPending: null,
		inputClosed: false,
		yieldToInput: false,
		routines,
	};
}

// Applies root's build.ms as batch checking does and makes its db current. Diagnostics
// still pending for the previous db are published first, by that db.
function selectProject(state: LspServerState, root: string): string {
	if (root == state.root) return "";
	const flushed = flushWithoutYielding(state.db);
	const opts = newCliOptions();
	opts.command = "lsp";
	const applied = applyProjectConfig(opts, root);
	if (!applied.ok) lspLog("build.ms: " + applied.error);
	state.entries.set(root, applied.ok ? Result.ok(applied.value.entry) : Result.err("build.ms: " + applied.error));
	let db = state.dbs.get(root);
	if (db == null) {
		db = createTransAmDb();
		db.routines = state.routines;
		const conflicts: string[] = [];
		dbSetResolverConfig(db, buildResolverConfig(opts.target, opts, null, conflicts));
		for (const problem of conflicts) lspLog("build.ms: " + problem);
		if (state.initialized) dbEnsurePrelude(db);
		db.cancelCtx.inputPending = state.inputPending;
		state.dbs.set(root, db);
	}
	if (state.initialized) {
		for (const entry of dbSetGlobalImports(db, extraGlobalImports())) lspLog(`globalImports entry '${entry}' in ${extraGlobalImportOrigin(entry)} resolves to no module`);
	}
	state.db = db;
	state.root = root;
	return flushed;
}

function flushWithoutYielding(db: TransAmDb): string {
	const pending = db.cancelCtx.inputPending;
	db.cancelCtx.inputPending = null;
	const flushed = publishPendingDiagnostics(db);
	db.cancelCtx.inputPending = pending;
	return flushed;
}

function refreshEveryProject(state: LspServerState, params: JsonValue): string {
	let flushed = "";
	for (const root of state.dbs.keys()) {
		flushed += selectProject(state, root);
		lspDispatch("workspace/didChangeWatchedFiles", "", params, state.db, state.completionCache);
	}
	return flushed;
}

// ===== Logging =====

function lspLog(msg: string): void {
	writeStderr("[LSP] " + msg + "\n");
}

// ===== Message Queue =====

struct QueuedMessage {
	body: string;
	params: JsonValue;
	malformed: boolean;
	method: string;
	id: string;
	cancelTarget: string;
	fileUri: string;
	receivedAt: float64;
}

const DID_CHANGE = "textDocument/didChange";
const CANCEL_REQUEST = "$/cancelRequest";

function parseQueuedMessage(body: string): QueuedMessage {
	const receivedAt = performance.now();
	const parsed = parseJson(body);
	if (!parsed.ok || parsed.value.kind != JsonKind.Object) {
		return { body, params: jsonNull(), malformed: true, method: "", id: "", cancelTarget: "", fileUri: "", receivedAt };
	}
	const root = parsed.value;
	const method = root.getDynamicField("method").asString();
	const params = root.getDynamicField("params");
	return {
		body,
		params,
		malformed: false,
		method,
		id: lspIdOf(root.getDynamicField("id")),
		cancelTarget: method == CANCEL_REQUEST ? lspIdOf(params.getDynamicField("id")) : "",
		fileUri: params.getDynamicField("textDocument").getDynamicField("uri").asString(),
		receivedAt,
	};
}

// Auto-fired methods that can be safely deduplicated per-file.
// For each (method, fileUri) pair, keep only the last occurrence.
function isAutoFired(method: string): boolean {
	return method == "textDocument/inlayHint"
		|| method == "textDocument/semanticTokens/full"
		|| method == "textDocument/documentHighlight";
}

// Indices the coalesce drops: an auto-fired request with a later one for the same (method, file),
// and a didChange whose next non-auto-fired message for the file is another didChange.
// Never drops lifecycle or other content-sync messages.
function coalesceDropped(queue: QueuedMessage[]): Set<int32> {
	const dropped = new Set<int32>();
	const autoFiredAhead = new Set<string>();
	const didChangeNext = new Set<string>();
	for (let i = queue.length - 1; i >= 0; i--) {
		const qm = queue[i];
		if (qm.fileUri.length == 0) continue;
		if (isAutoFired(qm.method)) {
			const key = qm.method + " " + qm.fileUri;
			if (autoFiredAhead.has(key)) dropped.add(i);
			autoFiredAhead.add(key);
			continue;
		}
		if (qm.method == DID_CHANGE && didChangeNext.has(qm.fileUri)) dropped.add(i);
		if (qm.method == DID_CHANGE) didChangeNext.add(qm.fileUri);
		else didChangeNext.delete(qm.fileUri);
	}
	return dropped;
}

function coalesceQueue(queue: QueuedMessage[]): QueuedMessage[] {
	const dropped = coalesceDropped(queue);
	const result: QueuedMessage[] = [];
	for (let i = 0; i < queue.length; i++) {
		if (!dropped.has(i)) result.push(queue[i]);
	}
	return result;
}

const REQUEST_CANCELLED: int32 = -32800;
const CONTENT_MODIFIED: int32 = -32801;
const PARSE_ERROR: int32 = -32700;
const INVALID_REQUEST: int32 = -32600;
const INTERNAL_ERROR: int32 = -32603;
const SERVER_NOT_INITIALIZED: int32 = -32002;
const REQUEST_FAILED: int32 = -32803;

function answerError(io: LspTransport, id: string, code: int32, message: string): void {
	if (id != "") io.write(lspFormatMessage(lspErrorResponse(id, code, message)));
}

function isCancelled(id: string, queue: QueuedMessage[], fromIdx: int32): boolean {
	for (let j = fromIdx; j < queue.length; j++) {
		if (queue[j].method == CANCEL_REQUEST && queue[j].cancelTarget == id) return true;
	}
	return false;
}

// Check if a request is superseded by a later didChange for the same file.
function isSuperseded(qm: QueuedMessage, queue: QueuedMessage[], fromIdx: int32): boolean {
	if (qm.fileUri.length == 0) return false;
	for (let j = fromIdx; j < queue.length; j++) {
		if (queue[j].method == DID_CHANGE && queue[j].fileUri == qm.fileUri) return true;
	}
	return false;
}

// ===== Main Loop =====

export function lspRunServer(loopLimit: int64): void {
	stdinDisableBuffering();  // Ensure select() sees all buffered data
	lspLog("MetaScript LSP server starting");
	const exitCode = lspServe(stdioTransport(), loopLimit);
	lspLog("MetaScript LSP server exiting");
	if (exitCode != 0) process.exit(exitCode);
}

function streamExitCode(end: FrameEnd): int32 {
	return end == FrameEnd.Closed ? 0 : 1;
}

export function lspServe(io: LspTransport, loopLimit: int64 = 0): int32 {
	const state = createServerState(loopLimit);
	state.inputPending = () => !state.inputClosed && io.hasBufferedData();
	state.db.cancelCtx.inputPending = state.inputPending;
	let carried: QueuedMessage[] = [];
	while (true) {
		// 1. Read first message (blocking wait) unless a stopped check left work to redo
		const queue: QueuedMessage[] = carried;
		carried = [];
		if (queue.length == 0) {
			const first = lspReadFrame(io);
			if (!first.ok) return streamExitCode(first.error);
			queue.push(parseQueuedMessage(first.value));
		}

		// 2. Drain all buffered messages (non-blocking)
		let streamOpen = true;
		let streamEnd = FrameEnd.Closed;
		while (streamOpen && io.hasBufferedData()) {
			const next = lspReadFrame(io);
			if (next.ok) {
				queue.push(parseQueuedMessage(next.value));
			} else {
				streamOpen = false;
				streamEnd = next.error;
			}
		}
		state.inputClosed = !streamOpen;

		// 3. Coalesce: dedup auto-fired + didChange per file
		const dropped = coalesceDropped(queue);
		const coalesced: QueuedMessage[] = [];
		for (let k = 0; k < queue.length; k++) {
			if (!dropped.has(k)) coalesced.push(queue[k]);
			else answerError(io, queue[k].id, CONTENT_MODIFIED, "ContentModified");
		}

		if (queue.length > 1) {
			lspLog("queue: " + queue.length + " drained, " + coalesced.length + " after coalesce");
		}

		// 4. Process in order
		let yielded = false;
		for (let qi = 0; qi < coalesced.length; qi++) {
			const qm = coalesced[qi];
			if (isAutoFired(qm.method) && isSuperseded(qm, coalesced, qi + 1)) {
				answerError(io, qm.id, CONTENT_MODIFIED, "ContentModified");
				continue;
			}
			if (qm.method == "exit") return state.shutdownRequested ? 0 : 1;
			if (qm.id != "" && isCancelled(qm.id, coalesced, qi + 1)) {
				answerError(io, qm.id, REQUEST_CANCELLED, "RequestCancelled");
				continue;
			}
			if (qm.id != "") {
				const delay = performance.now() - qm.receivedAt;
				writeStderr(`[LSP-QUEUE] ${qm.method} id=${qm.id} delay=${delay}ms\n`);
			}
			try {
				const response = processQueued(qm, state);
				if (response.length > 5000) {
					writeStderr(`[LSP] sending response len=${response.length} method=${qm.method}\n`);
				}
				if (response.length > 0) io.write(response);
			} catch (e) {
				lspLog("Handler error: " + e);
				answerError(io, qm.id, INTERNAL_ERROR, "internal error: " + e);
				resetCancel(state.db.cancelCtx);
				state.yieldToInput = false;
			}
			if (state.yieldToInput) {
				state.yieldToInput = false;
				yielded = true;
				for (let k = qm.id != "" ? qi : qi + 1; k < coalesced.length; k++) carried.push(coalesced[k]);
				break;
			}
		}
		if (yielded) continue;

		// 5. Post-drain: publish diagnostics for the last changed file.
		// Only the FINAL content state gets type-checked — intermediate keystrokes skipped.
		const pendingDiag = publishPendingDiagnostics(state.db);
		if (pendingDiag.length > 0) io.write(pendingDiag);
		dbSettle(state.db);
		resetCancel(state.db.cancelCtx);
		writeStderr(`[LSP-STATS] ${dbStats(state.db)}\n`);
		if (!streamOpen) return streamExitCode(streamEnd);
	}
	return 0;
}

// ===== Message Processing =====

function trackLifecycle(state: LspServerState, method: string, initialize: LspInitializeParams | null): void {
	if (initialize != null) {
		state.initialized = true;
		state.watchFilesThroughClient = clientSupportsWatchedFileRegistration(initialize);
		const root = resolveRuntimeDir();
		if (root.length > 0) {
			dbSetStdPath(state.db, root + "/std");
			installModuleNameRoots(root + "/std", "");
		}
		dbEnsurePrelude(state.db);
	}
	if (method == "shutdown") state.shutdownRequested = true;
}

function logIfSlow(what: string, ms: float64): void {
	if (ms > 50) writeStderr("[LSP] " + what + " " + ms + "ms\n");
}

// Process a single JSON-RPC message. Returns wire-formatted response(s)
// (Content-Length + JSON), or "" if no response needed.
// For didOpen, appends transitive diagnostics notifications.
export function processMessage(msg: string, state: LspServerState): string {
	return processQueued(parseQueuedMessage(msg), state);
}

function navigationScope(state: LspServerState, method: string): Result<string[] | null, string> {
	const completion = method == "textDocument/completion";
	if (!completion && method != "textDocument/references" && method != "textDocument/rename") return Result.ok(null);
	const config = state.entries.get(state.root);
	if (config == null) return Result.ok(null);
	if (!config.ok) return Result.err(config.error);
	if (config.value == "") return Result.ok(null);
	if (completion) {
		const roots = entryRoots(state.db, state.root, config.value);
		return roots.ok ? Result.ok(roots.value) : Result.err(roots.error);
	}
	const universe = projectUniverse(state.db, state.root, config.value);
	return universe.ok ? Result.ok(universe.value) : Result.err(universe.error);
}

function processQueued(qm: QueuedMessage, state: LspServerState): string {
	if (qm.malformed) return lspFormatMessage(lspErrorResponse("null", PARSE_ERROR, "ParseError"));
	const method = qm.method;
	const idStr = qm.id;
	if (state.shutdownRequested) {
		const refusal = lspErrorResponse(idStr, INVALID_REQUEST, "InvalidRequest: server is shutting down");
		return idStr == "" ? "" : lspFormatMessage(refusal);
	}
	if (!state.initialized && method != "initialize") {
		const refusal = lspErrorResponse(idStr, SERVER_NOT_INITIALIZED, "ServerNotInitialized: " + method + " before initialize");
		return idStr == "" ? "" : lspFormatMessage(refusal);
	}
	const params = qm.params;
	let initialize: LspInitializeParams | null = null;
	if (method == "initialize") {
		const decoded = decodeInitializeParams(params);
		if (!decoded.ok) {
			const refusal = lspInvalidParams(idStr, method, decoded.error);
			return refusal == "" ? "" : lspFormatMessage(refusal);
		}
		initialize = decoded.value;
	}
	trackLifecycle(state, method, initialize);
	if (method == "initialized") {
		return state.watchFilesThroughClient ? lspFormatMessage(watchedFilesRegistration()) : "";
	}

	const projectFile = qm.fileUri != "" ? lspUriToPath(qm.fileUri) : method == "completionItem/resolve" ? completionResolvePath(params) : "";
	let flushed = projectFile != "" ? selectProject(state, findProjectRoot(projectFile)) : "";

	const isCompletion = method == "textDocument/completion";
	if (isCompletion) writeStderr("[LSP] >>> " + method + " id=" + idStr + "\n");
	let json = "";
	const t0 = performance.now();
	try {
		if (method == "workspace/didChangeWatchedFiles") flushed += refreshEveryProject(state, params);
		else {
			const scope = navigationScope(state, method);
			json = scope.ok
				? lspDispatch(method, idStr, params, state.db, state.completionCache, scope.value)
				: lspErrorResponse(idStr, REQUEST_FAILED, scope.error);
		}
	} catch (e) {
		const errMsg = e != null ? "" + e : "unknown error";
		writeStderr("LSP handler crash: " + method + " — " + errMsg + "\n");
		if (idStr != "") json = lspErrorResponse(idStr, INTERNAL_ERROR, "internal error: " + errMsg);
	}
	const elapsed = performance.now() - t0;

	const stopped = state.db.cancelCtx.stoppedForInput;
	resetCancel(state.db.cancelCtx);
	if (stopped) {
		state.yieldToInput = true;
		clearCompletionCache(state.completionCache);
		if (idStr != "") return flushed;
	}

	if (json == "") {
		logIfSlow(method + " (notif)", elapsed);
		return flushed;
	}

	if (isCompletion) {
		writeStderr("[LSP] <<< completion id=" + idStr + " " + elapsed + "ms len=" + json.length + "\n");
	}
	let result = flushed + lspFormatMessage(json);

	// Append transitive diagnostics on didOpen (didChange handled in post-drain).
	if (method == "textDocument/didOpen") {
		const path = lspUriToPath(qm.fileUri);
		if (checkDependentsUnlessStopped(state.db, path)) {
			result += buildTransitiveDiagnosticsWire(state.db, path);
		} else {
			resetCancel(state.db.cancelCtx);
			markDependentsStale(path);
			state.yieldToInput = true;
		}
	}

	logIfSlow(method + " id=" + idStr, elapsed);
	return result;
}

// ===== Tests =====
test "create state" {
	const state = createServerState();
	assert !state.initialized;
	assert !state.shutdownRequested;
}

test "initialize sets flag" {
	const state = createServerState();
	const initMsg = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"capabilities\":{}}}";
	const response = processMessage(initMsg, state);
	assert state.initialized;
	assert response.length > 0;
	assert response.startsWith("Content-Length: ");
}

test "an initialize without capabilities answers InvalidParams and leaves the server uninitialized" {
	const state = createServerState();
	const response = processMessage("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{}}", state);
	assert !state.initialized;
	assert response.includes("\"code\":-32602"), response;
}

test "shutdown sets flag" {
	const state = initializedState();
	const shutdownMsg = "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"shutdown\",\"params\":{}}";
	processMessage(shutdownMsg, state);
	assert state.shutdownRequested;
}

const INITIALIZE_MESSAGE = "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"capabilities\":{}}}";

function initializedState(): LspServerState {
	const state = createServerState();
	processMessage(INITIALIZE_MESSAGE, state);
	return state;
}

test "hover on unknown uri returns wire response" {
	const state = initializedState();
	const hoverMsg = "{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"textDocument/hover\",\"params\":{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":0,\"character\":0}}}";
	const response = processMessage(hoverMsg, state);
	assert response.length > 0;
}

test "a request before initialize answers ServerNotInitialized and a notification is dropped" {
	const state = createServerState();
	const refused = processMessage("{\"jsonrpc\":\"2.0\",\"id\":3,\"method\":\"textDocument/hover\",\"params\":{" + HOVER_PARAMS + "}}", state);
	assert refused.indexOf("\"id\":3,\"error\":{\"code\":-32002", 0) > 0, refused;
	assert !state.initialized;
	const opened = processMessage("{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"file:///test.ms\",\"languageId\":\"metascript\",\"version\":1,\"text\":\"const x = 1;\"}}}", state);
	assert opened == "";
	assert getFileId(state.db.fileInput, "/test.ms") < 0;
	const answered = processMessage(INITIALIZE_MESSAGE, state);
	assert answered.indexOf("\"capabilities\"", 0) > 0;
}

test "an unknown request answers MethodNotFound with its id and an unknown notification stays silent" {
	const state = initializedState();
	const answered = processMessage("{\"jsonrpc\":\"2.0\",\"id\":\"q7\",\"method\":\"workspace/unheardOf\",\"params\":{}}", state);
	assert answered.indexOf("\"id\":\"q7\",\"error\":{\"code\":-32601", 0) > 0, answered;
	assert processMessage("{\"jsonrpc\":\"2.0\",\"method\":\"workspace/unheardOf\",\"params\":{}}", state) == "";
}

test "unknown notification returns empty" {
	const state = createServerState();
	const notif = "{\"jsonrpc\":\"2.0\",\"method\":\"$/setTrace\",\"params\":{\"value\":\"off\"}}";
	const response = processMessage(notif, state);
	assert response == "";
}

test "content length parsing" {
	assert lspParseContentLength("Content-Length: 52") == 52;
	assert lspParseContentLength("Content-Length: 0") == 0;
	assert lspParseContentLength("Content-Type: text") == -1;
}

function queued(body: string, method: string, fileUri: string): QueuedMessage {
	return { body, params: jsonNull(), method, id: "", cancelTarget: "", fileUri, receivedAt: 0 };
}

test "coalesce empty queue" {
	const q: QueuedMessage[] = [];
	const r = coalesceQueue(q);
	assert r.length == 0;
}

test "coalesce single message" {
	const q: QueuedMessage[] = [];
	q.push(queued("", "textDocument/hover", "file:///a.ms"));
	const r = coalesceQueue(q);
	assert r.length == 1;
}

test "coalesce deduplicates auto-fired same file" {
	const q: QueuedMessage[] = [];
	q.push(queued("1", "textDocument/inlayHint", "file:///a.ms"));
	q.push(queued("2", "textDocument/hover", "file:///a.ms"));
	q.push(queued("3", "textDocument/inlayHint", "file:///a.ms"));
	const r = coalesceQueue(q);
	// First inlayHint deduped, hover kept, second inlayHint kept
	assert r.length == 2;
	assert r[0].body == "2";
	assert r[1].body == "3";
}

test "coalesce keeps different files" {
	const q: QueuedMessage[] = [];
	q.push(queued("1", "textDocument/inlayHint", "file:///a.ms"));
	q.push(queued("2", "textDocument/inlayHint", "file:///b.ms"));
	const r = coalesceQueue(q);
	assert r.length == 2;
}

test "coalesce deduplicates didChange same file" {
	const q: QueuedMessage[] = [];
	q.push(queued("1", "textDocument/didChange", "file:///a.ms"));
	q.push(queued("2", "textDocument/didChange", "file:///a.ms"));
	const r = coalesceQueue(q);
	assert r.length == 1;
	assert r[0].body == "2";
}

test "isSuperseded by later didChange" {
	const q: QueuedMessage[] = [];
	q.push(queued("1", "textDocument/inlayHint", "file:///a.ms"));
	q.push(queued("2", "textDocument/didChange", "file:///a.ms"));
	assert isSuperseded(q[0], q, 1);
	assert !isSuperseded(q[1], q, 2);
}

test "isSuperseded not by different file" {
	const q: QueuedMessage[] = [];
	q.push(queued("1", "textDocument/inlayHint", "file:///a.ms"));
	q.push(queued("2", "textDocument/didChange", "file:///b.ms"));
	assert !isSuperseded(q[0], q, 1);
}

const HOVER_PARAMS = "\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":0,\"character\":0}";

test "a nested id in params does not replace the request id" {
	const state = initializedState();
	const response = processMessage("{\"method\":\"textDocument/hover\",\"params\":{\"id\":7," + HOVER_PARAMS + "},\"id\":1}", state);
	assert response.indexOf("\"id\":1,", 0) > 0;
	assert response.indexOf("\"id\":7", 0) < 0;
}

test "a nested method in params does not replace the dispatched method" {
	const state = initializedState();
	const response = processMessage("{\"params\":{\"method\":\"workspace/other\",\"id\":7," + HOVER_PARAMS + "},\"method\":\"textDocument/hover\",\"id\":1}", state);
	assert response.indexOf("\"id\":1,", 0) > 0;
	assert response.indexOf("\"id\":7", 0) < 0;
}

test "a body that is not a JSON object answers ParseError with a null id" {
	const state = createServerState();
	for (const body of ["{\"id\":1,\"method\":\"textDocument/hover\"", "[1,2]"]) {
		const response = processMessage(body, state);
		assert response.indexOf("\"id\":null,\"error\":{\"code\":-32700", 0) > 0;
	}
}

// ===== Wire-level completion =====
// These drive the SAME path an editor does — processMessage over JSON-RPC —
// not just the handler. The bug074 segfault lived in dispatch-and-below and was
// invisible to handler fixtures: a completion in a file holding `let v: uin`
// (no initializer) killed the process, so the editor saw a dead server rather
// than a bad response. Pre-fix these tests take the runner down with them.

const KW_WIRE_URI = "file:///lspkw.ms";
const KW_WIRE_TEXT = "conv\\nlet v: uin\\n";

function kwWireState(): LspServerState {
	const state = createServerState();
	processMessage("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"capabilities\":{}}}", state);
	processMessage("{\"jsonrpc\":\"2.0\",\"method\":\"textDocument/didOpen\",\"params\":{\"textDocument\":{\"uri\":\"" + KW_WIRE_URI + "\",\"languageId\":\"metascript\",\"version\":1,\"text\":\"" + KW_WIRE_TEXT + "\"}}}", state);
	return state;
}

function kwWireCompletion(state: LspServerState, id: string, line: number, col: number): string {
	const msg = "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"method\":\"textDocument/completion\",\"params\":{\"textDocument\":{\"uri\":\"" + KW_WIRE_URI + "\"},\"position\":{\"line\":" + line.toString() + ",\"character\":" + col.toString() + "}}}";
	return processMessage(msg, state);
}

test "wire completion: statement position offers keywords" {
	const response = kwWireCompletion(kwWireState(), "2", 0, 4);
	assert response.indexOf("\"label\":\"converter\"", 0) >= 0;
}

test "wire completion: annotation position offers type keywords only" {
	const response = kwWireCompletion(kwWireState(), "2", 1, 10);
	assert response.indexOf("\"label\":\"uint32\"", 0) >= 0;
	assert response.indexOf("\"label\":\"function\"", 0) < 0;
}

test "wire completion: response is a framed message carrying its id" {
	const response = kwWireCompletion(kwWireState(), "7", 0, 4);
	assert response.indexOf("Content-Length:", 0) == 0;
	assert response.indexOf("\"id\":7", 0) > 0;
}

test "wire completion: the server survives a file with an absent child slot" {
	const state = kwWireState();
	const first = kwWireCompletion(state, "2", 0, 4);
	assert first.length > 0;
	const second = kwWireCompletion(state, "3", 1, 10);
	assert second.indexOf("\"id\":3", 0) > 0;
	const hover = processMessage("{\"jsonrpc\":\"2.0\",\"id\":4,\"method\":\"textDocument/hover\",\"params\":{\"textDocument\":{\"uri\":\"" + KW_WIRE_URI + "\"},\"position\":{\"line\":0,\"character\":1}}}", state);
	assert hover.length > 0;
}

// ===== Project config per opened file =====

test "an opened file's msc.lock packages reach that project's resolver" {
	const dir = `${tmpDir()}/msc-lsplock`;
	ensureDir(dir);
	const root = realpath(dir);
	writeFile(`${root}/build.ms`, "const config = {};\nexport default config;\n");
	writeFile(`${root}/msc.lock`, "{\"version\":1,\"packages\":{\"pkg@1.2.3\":{\"version\":\"1.2.3\"}}}");
	const state = initializedState();
	const uri = lspJsonString(`file://${root}/main.ms`);
	processMessage(`{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":${uri},"languageId":"metascript","version":1,"text":"export const v: int32 = 1;"}}}`, state);
	const at = state.db.resolverConfig.aliasKeys.indexOf("pkg");
	assert at >= 0;
	assert state.db.resolverConfig.aliasValues[at] == registrySrcPath("pkg", "1.2.3");
}

test "completion resolve runs in the project of the file it was listed for" {
	const roots: string[] = [];
	for (const name of ["listed", "other"]) {
		const dir = `${tmpDir()}/msc-lspresolve/${name}`;
		ensureDir(dir);
		const root = realpath(dir);
		writeFile(`${root}/build.ms`, "const config = {};\nexport default config;\n");
		writeFile(`${root}/lib.ms`, "export function resolveTwin(): int32 { return 1; }\n");
		roots.push(root);
	}
	const state = initializedState();
	const open = (root: string, text: string): void => {
		processMessage(`{"jsonrpc":"2.0","method":"textDocument/didOpen","params":{"textDocument":{"uri":${lspJsonString(`file://${root}/main.ms`)},"languageId":"metascript","version":1,"text":${lspJsonString(text)}}}}`, state);
	};
	open(roots[0], "import { } from \"./lib\";\nresolveT");
	const listed = processMessage(`{"jsonrpc":"2.0","id":5,"method":"textDocument/completion","params":{"textDocument":{"uri":${lspJsonString(`file://${roots[0]}/main.ms`)}},"position":{"line":1,"character":8}}}`, state);
	let data = "";
	for (const body of lspSplitFrames(listed)) {
		const found = completionDataOf(body, "resolveTwin");
		if (found.length > 0) data = found[0];
	}
	assert data != "", listed;
	open(roots[1], "const other = 1;\n");
	const resolved = processMessage(`{"jsonrpc":"2.0","id":6,"method":"completionItem/resolve","params":{"label":"resolveTwin","data":${lspJsonString(data)}}}`, state);
	assert resolved.indexOf("\"detail\":\"() => int32 (from ./lib)\"", 0) >= 0, resolved;
	assert resolved.indexOf("\"newText\":\"resolveTwin\"", 0) >= 0, resolved;
}

// ===== Framed replay through lspServe =====
// Scenarios live in replayScenarios.ms so a process driver runs the same ones.

function replay(drains: string[][], projectDir: string = ""): LspReplay {
	const chunks: string[] = [];
	for (const drain of drains) chunks.push(drain.join(""));
	const wire = createMemoryWire(chunks);
	const exitCode = lspServe(memoryTransport(wire));
	const output = projectDir == "" ? wire.output : replaceInFrames(wire.output, projectUri(projectDir), PROJECT_URI);
	return lspTranscript(output, exitCode, wire.nextChunk);
}

function memoryProjectDir(name: string): string {
	const dir = `${tmpDir()}/mscLspMemory/${scenarioSlug(name)}`;
	ensureDir(dir);
	return realpath(dir).replaceAll("\\", "/");
}

function runMemoryScenario(name: string): string {
	const found = lspScenarioByName(name);
	if (!found.ok) {
		writeStderr(found.error + "\n");
		return found.error;
	}
	const scenario = found.value;
	let drains = scenario.drains;
	let projectDir = "";
	const project = scenario.project;
	if (project != null) {
		projectDir = memoryProjectDir(name);
		const moved = materialiseProject(project, drains, projectDir);
		if (!moved.ok) {
			writeStderr("replay: " + name + ": " + moved.error + "\n");
			return moved.error;
		}
		drains = moved.value;
	}
	const r = replay(drains, projectDir);
	let failure = scenario.check(r);
	const invariant = scenario.checkAnyBatching;
	if (failure == "" && invariant != null) failure = invariant(r);
	if (failure != "") writeStderr("replay: " + name + ": " + failure + "\n");
	return failure;
}

test "replay: initialize, open with an error, then a fix clears it" {
	assert runMemoryScenario("initialize, open with an error, then a fix clears it") == "";
}

test "replay: Content-Length counts bytes of a multibyte request body" {
	assert runMemoryScenario("Content-Length counts bytes of a multibyte request body") == "";
}

test "replay: two edits in one drain publish once, in two drains publish twice" {
	assert runMemoryScenario("two edits in one drain publish once") == "";
	assert runMemoryScenario("two edits in two drains publish twice") == "";
}

test "replay: a request between two edits answers the edit before it" {
	assert runMemoryScenario("a request between two edits answers the edit before it") == "";
}

test "replay: superseded and coalesced requests answer ContentModified" {
	assert runMemoryScenario("superseded and coalesced requests answer ContentModified") == "";
}

test "replay: request ids come back exactly, number and string" {
	assert runMemoryScenario("request ids come back exactly, number and string") == "";
}

test "replay: shutdown answers null and the server waits for exit" {
	assert runMemoryScenario("shutdown answers null and the server waits for exit") == "";
}

test "replay: after shutdown a request answers InvalidRequest and a notification is dropped" {
	assert runMemoryScenario("after shutdown a request answers InvalidRequest and a notification is dropped") == "";
}

test "replay: exit ends the loop at once, its code says whether shutdown came first" {
	assert runMemoryScenario("exit after shutdown ends the loop at once with code 0") == "";
	assert runMemoryScenario("exit without shutdown ends the loop with code 1") == "";
	assert runMemoryScenario("input closed before exit ends the loop with code 0") == "";
}

test "replay: a frame cut short by EOF is not processed and ends the server" {
	assert runMemoryScenario("a body cut short by EOF is not processed and ends the server with code 1") == "";
	assert runMemoryScenario("a header cut short by EOF ends the server with code 0") == "";
}

test "replay: a cancelled request still in the drain answers RequestCancelled" {
	assert runMemoryScenario("a cancelled request still in the drain answers RequestCancelled") == "";
}

test "replay: position edits past non-ASCII text shift the diagnostic and the definition" {
	assert runMemoryScenario("position edits past non-ASCII text shift the diagnostic and the definition, a fix clears it") == "";
}

test "replay: a dependency edit re-checks the dependent" {
	assert runMemoryScenario("a dependency edit re-checks the dependent and clears or raises its diagnostic") == "";
}

test "replay: cancelled requests do not poison the checks after them" {
	assert runMemoryScenario("cancelled requests do not poison the checks after them") == "";
}

test "replay: an unused import warns in the editor and in batch checking" {
	assert runMemoryScenario("an unused import warns in the editor and in batch checking") == "";
}

test "replay: build.ms config reaches the editor as it reaches batch checking" {
	assert runMemoryScenario("build.ms config reaches the editor as it reaches batch checking") == "";
}

test "replay: two projects in one session each keep their own build.ms" {
	assert runMemoryScenario("two projects in one session each keep their own build.ms") == "";
}

test "replay: a macro from a build.ms global import expands in the editor" {
	assert runMemoryScenario("a macro from a build.ms global import expands in the editor") == "";
}

test "replay: a macro passes its std/meta Node to a std/meta function" {
	assert runMemoryScenario("a macro passes its std/meta Node to a std/meta function") == "";
}

test "replay: an imported macro passes its std/meta Node to a std/meta function" {
	assert runMemoryScenario("an imported macro passes its std/meta Node to a std/meta function") == "";
}

test "replay: a dependency shared by two projects resolves through each project's own deps" {
	assert runMemoryScenario("a dependency shared by two projects resolves through each project's own deps") == "";
}

test "replay: a class reached through a build.ms global import is the class its importer names" {
	assert runMemoryScenario("a class reached through a build.ms global import is the class its importer names") == "";
}

test "replay: a generic class from a macro module reached through a build.ms global import keeps its identity" {
	assert runMemoryScenario("a generic class from a macro module reached through a build.ms global import keeps its identity") == "";
}

test "replay: an edit to a build.ms global import reaches the modules that use its names" {
	assert runMemoryScenario("an edit to a build.ms global import reaches the modules that use its names") == "";
}

test "replay: a module a build.ms global import reaches does not see the global import, as in batch checking" {
	assert runMemoryScenario("a module a build.ms global import reaches does not see the global import, as in batch checking") == "";
}

test "replay: a generic instantiated from an importer reads its module's inferred const" {
	assert runMemoryScenario("a generic instantiated from an importer reads its module's inferred const") == "";
}

test "replay: a generic from a module that imports a macro reads that module's imports" {
	assert runMemoryScenario("a generic from a module that imports a macro reads that module's imports") == "";
	assert runMemoryScenario("a generic from a module that imports a macro reached through a build.ms global import reads that module's imports") == "";
}

test "replay: a module the second build.ms global import reaches sees the first one only" {
	assert runMemoryScenario("a module the second build.ms global import reaches sees the first one only") == "";
}

test "replay: a build.ms module pass still applies after the session checked another project" {
	assert runMemoryScenario("a build.ms module pass still applies after the session checked another project") == "";
}

test "replay: member completion lists exactly the members, fields as Field and methods as Method" {
	assert runMemoryScenario("member completion lists exactly the members, fields as Field and methods as Method") == "";
}

test "replay: signature help after a nested call counts only the outer call's arguments" {
	assert runMemoryScenario("signature help after a nested call counts only the outer call's arguments") == "";
}

test "replay: scope completion lists the function's locals and sorts the file's names before keywords" {
	assert runMemoryScenario("scope completion lists the function's locals and sorts the file's names before keywords") == "";
}

test "replay: hover inside an identifier answers the range of the whole identifier" {
	assert runMemoryScenario("hover inside an identifier answers the range of the whole identifier") == "";
}

test "replay: completion after . on a generic instance and after ?. on an optional value" {
	assert runMemoryScenario("completion after . on a generic instance and after ?. on an optional value") == "";
}

test "replay: member completion after non-ASCII text on the same line reads the UTF-16 column" {
	assert runMemoryScenario("member completion after non-ASCII text on the same line reads the UTF-16 column") == "";
}

test "replay: a cached identifier completion does not answer a member completion on the same line, nor the reverse" {
	assert runMemoryScenario("a cached identifier completion does not answer a member completion on the same line, nor the reverse") == "";
}

test "replay: an unknown request answers MethodNotFound and an unknown notification is dropped" {
	assert runMemoryScenario("an unknown request answers MethodNotFound and an unknown notification is dropped") == "";
}

test "replay: params are read by field, whatever their key order or spacing" {
	assert runMemoryScenario("a code action reads its own range when the context's diagnostics come first") == "";
	assert runMemoryScenario("params spaced around their colons read as compact params do") == "";
}

test "replay: params that lack or mistype a field it reads are refused" {
	assert runMemoryScenario("a request whose params lack or mistype a field it reads answers InvalidParams, a notification's changes nothing") == "";
}

test "replay: a request before initialize answers ServerNotInitialized and does not end the session" {
	assert runMemoryScenario("a request before initialize answers ServerNotInitialized and does not end the session") == "";
}

test "replay: an edit followed by a close in one drain publishes nothing more for the closed document" {
	assert runMemoryScenario("an edit followed by a close in one drain publishes nothing more for the closed document") == "";
}

test "replay: a didChange with several content changes takes the last text" {
	assert runMemoryScenario("a didChange with several content changes takes the last text") == "";
}

test "replay: configured entry navigation ignores open history" {
	assert runMemoryScenario("references and rename follow the configured entry's closure whichever importer is open") == "";
}

test "replay: entry edits remove unopened navigation targets and undo restores them" {
	assert runMemoryScenario("an entry edit that drops an unopened importer drops it from references and rename, and undo restores it") == "";
}

test "replay: signature help counts the commas before the cursor, and none after the closing parenthesis" {
	assert runMemoryScenario("signature help counts the commas before the cursor, and none after the closing parenthesis") == "";
}

// ===== Exports a top-level macro statement splices =====
// lib.ms gets `export interface Foo` only from the macro statement `fooBody(0);`, so an
// importer checked before lib.ms sees Foo only if the macro statement was expanded.

const SPLICE_MAC = 'import { Node, NodeKind } from "std/meta";
export macro fooBody(node: Node): Node {
	const L = node.line;
	const C = node.column;
	return {
		kind: NodeKind.SpliceMany, line: L, column: C,
		spliceNodes: [{
			kind: NodeKind.ExportDecl, line: L, column: C,
			exportedDecl: {
				kind: NodeKind.InterfaceDecl, line: L, column: C,
				interfaceName: "NAME", interfaceFields: ["x"], interfaceFieldTypes: ["number | null"], interfaceExtends: [],
				nameLocation: { line: L, column: C },
			},
		}],
	};
}
';
const SPLICE_USE = 'import { Foo } from "./lib";
const f: Foo = { x: 2 };
console.log(f.x == f.x);
';
const SPLICE_TAKE = 'import { makeFoo } from "./lib";
function take(v: string | null): void { console.log(v == v); }
take(makeFoo());
';

function spliceMac(name: string): string {
	return SPLICE_MAC.replace("NAME", name);
}

function spliceLib(statement: string): string {
	return 'import { fooBody } from "./mac";\n' + statement + '\nexport function makeFoo(): Foo {\n\treturn { x: 1 };\n}\n';
}

function spliceDir(name: string): string {
	const dir = normalize(tmpDir() + "/msc-lspsplice-" + name);
	mkdir(dir);
	return dir;
}

function writeSpliceTriple(dir: string, user: string): string[] {
	const files = [["mac.ms", spliceMac("Foo")], ["user.ms", user], ["lib.ms", spliceLib("fooBody(0);")]];
	const opens: string[] = [];
	for (const f of files) {
		writeFile(dir + "/" + f[0], f[1]);
		opens.push(notification("textDocument/didOpen", openParams(lspPathToUri(dir + "/" + f[0]), f[1])));
	}
	return frames(opens);
}

function publishesOf(r: LspReplay, uri: string): string {
	const publishes: string[] = [];
	for (const m of r.messages) {
		if (m.getDynamicField("method").asString() != "textDocument/publishDiagnostics") continue;
		const params = m.getDynamicField("params");
		if (params.getDynamicField("uri").asString() != uri) continue;
		const diagnostics = params.getDynamicField("diagnostics");
		const items: string[] = [];
		for (let i = 0; i < diagnostics.length(); i++) {
			const d = diagnostics.at(i);
			const start = d.getDynamicField("range").getDynamicField("start");
			items.push(start.getDynamicField("line").asInt32(-1) + ":" + start.getDynamicField("character").asInt32(-1)
				+ " " + d.getDynamicField("message").asString());
		}
		publishes.push("[" + items.join("; ") + "]");
	}
	const text = publishes.join(" ");
	writeStderr("splice: " + uri + " publishes " + text + "\n");
	return text;
}

test "a type a macro statement exports reaches an importer opened before its module" {
	const dir = spliceDir("use");
	const r = replay([initializeDrain(), writeSpliceTriple(dir, SPLICE_USE)]);
	assert publishesOf(r, lspPathToUri(dir + "/user.ms")) == "[]";
}

test "a real error through a macro-spliced type is reported once, as batch checking reports it" {
	const dir = spliceDir("take");
	const r = replay([initializeDrain(), writeSpliceTriple(dir, SPLICE_TAKE)]);
	assert publishesOf(r, lspPathToUri(dir + "/user.ms")) == "[2:4 Argument type mismatch in 'take' arg 0: got Foo, expected string | null]";
}

test "editing the macro statement or the macro re-checks the importer of the spliced type" {
	const dir = spliceDir("edit");
	const lib = lspPathToUri(dir + "/lib.ms");
	const mac = lspPathToUri(dir + "/mac.ms");
	const r = replay([
		initializeDrain(),
		writeSpliceTriple(dir, SPLICE_USE),
		frames([notification("textDocument/didChange", changeParams(lib, 2, spliceLib("")))]),
		frames([notification("textDocument/didChange", changeParams(lib, 3, spliceLib("fooBody(0);")))]),
		frames([notification("textDocument/didChange", changeParams(mac, 2, spliceMac("Bar")))]),
		frames([notification("textDocument/didChange", changeParams(mac, 3, spliceMac("Foo")))]),
	]);
	const missing = "[0:0 Module './lib' has no export 'Foo']";
	assert publishesOf(r, lspPathToUri(dir + "/user.ms")) == ["[]", missing, "[]", missing, "[]"].join(" ");
}

const HOME_LIB = 'import { fooBody } from "./mac";
fooBody(0);
export class Home {
	n: int32 = 1;
}
export function built(h: Home, f: Foo): int32 {
	return f.x == null ? h.n : 0;
}
';
const HOME_GEN = 'import { Home, Foo, built } from "./lib";
export function each<T>(x: T, h: Home, f: Foo): int32 {
	return built(h, f);
}
';
const HOME_USER = 'import { each } from "./gen";
import { Home, Foo } from "./lib";
const f: Foo = { x: null };
console.log(each<int32>(1, new Home(), f));
';

test "a class from a macro-importing module keeps one identity for a generic checked before its importer" {
	const dir = spliceDir("home");
	const files = [["mac.ms", spliceMac("Foo")], ["lib.ms", HOME_LIB], ["gen.ms", HOME_GEN], ["user.ms", HOME_USER]];
	for (const f of files) writeFile(dir + "/" + f[0], f[1]);
	const gen = lspPathToUri(dir + "/gen.ms");
	const user = lspPathToUri(dir + "/user.ms");
	const r = replay([
		initializeDrain(),
		frames([notification("textDocument/didOpen", openParams(gen, HOME_GEN))]),
		frames([notification("textDocument/didOpen", openParams(user, HOME_USER))]),
	]);
	assert publishesOf(r, gen) == "[]";
	assert publishesOf(r, user) == "[]";
}

const BUILT_LIB = 'export class Home {
	n: int32 = 1;
}
export function built(h: Home, f: string | null): int32 {
	return f == null ? h.n : 0;
}
';
const BUILT_GEN = 'import { Home, built } from "./lib";
export function each<T>(x: T, h: Home): int32 {
	return built(h, null);
}
';
const BUILT_USER = 'import { each } from "./gen";
import { Home } from "./lib";
console.log(each<int32>(1, new Home()));
';

test "a generic from a module not checked yet resolves its own module's imports" {
	const dir = spliceDir("built");
	const files = [["lib.ms", BUILT_LIB], ["gen.ms", BUILT_GEN], ["user.ms", BUILT_USER]];
	for (const f of files) writeFile(dir + "/" + f[0], f[1]);
	const user = lspPathToUri(dir + "/user.ms");
	const r = replay([initializeDrain(), frames([notification("textDocument/didOpen", openParams(user, BUILT_USER))])]);
	assert publishesOf(r, user) == "[]";
}

const DRIFT_LIB = 'import { k } from "./d";
export class Home {
	n: int32 = k;
}
export function mk(): Home {
	return new Home();
}
';
const DRIFT_MID = 'import { Home } from "./lib";
export function take(h: Home): int32 {
	return h.n;
}
';
const DRIFT_USER = 'import { mk } from "./lib";
import { take } from "./mid";
console.log(take(mk()));
';

test "an upstream edit re-registers an unchanged module against its dependency's current class" {
	const dir = spliceDir("drift");
	const files = [["d.ms", "export const k: int32 = 1;\n"], ["lib.ms", DRIFT_LIB], ["mid.ms", DRIFT_MID], ["user.ms", DRIFT_USER]];
	for (const f of files) writeFile(dir + "/" + f[0], f[1]);
	const lib = lspPathToUri(dir + "/lib.ms");
	const user = lspPathToUri(dir + "/user.ms");
	const r = replay([
		initializeDrain(),
		frames([notification("textDocument/didOpen", openParams(lib, DRIFT_LIB))]),
		frames([notification("textDocument/didOpen", openParams(user, DRIFT_USER))]),
		frames([notification("textDocument/didChange", changeParams(lspPathToUri(dir + "/d.ms"), 2, "export const k: int32 = 2;\n"))]),
	]);
	assert publishesOf(r, user) == "[]";
}

// ===== Input that arrives while a check runs =====
// Three chunks are read before the late one is armed (initialize, open, edit+requests); the
// first empty probe after that ends the drain and each later one precedes a top-level statement.

const LATE_URI = "file:///lsp-late/a.ms";
const LATE_V1 = "const a = 1;\nconst b = a;\nexport const value: int32 = 42;\n";
const LATE_V2 = "const a = 1;\nconst b = a;\nexport const value: string = \"x\";\n";
const LATE_WRONG = "const a = 1;\nconst b = a;\nexport const value: int32 = \"x\";\n";
const LATE_V3 = "const a = 1;\nconst b = a;\nexport const value: boolean = true;\n";

function lateReplay(drains: string[][], late: string[], atEmptyProbe: int32): LspReplay {
	const chunks: string[] = [];
	for (const drain of drains) chunks.push(drain.join(""));
	const wire = createLateInputWire(chunks, late.join(""), drains.length, atEmptyProbe);
	const exitCode = lspServe(memoryTransport(wire));
	return lspTranscript(wire.output, exitCode, wire.nextChunk);
}

function answerTo(r: LspReplay, id: int32): JsonValue {
	for (const m of r.messages) {
		if (m.getDynamicField("id").asInt32(-1) == id) return m;
	}
	throw new Error("no answer to " + id);
}

function errorCodeOf(r: LspReplay, id: int32): int32 {
	return answerTo(r, id).getDynamicField("error").getDynamicField("code").asInt32(0);
}

function hoverOf(r: LspReplay, id: int32): string {
	return answerTo(r, id).getDynamicField("result").getDynamicField("contents").getDynamicField("value").asString();
}

function lateHover(id: string): string {
	return frames([request(id, "textDocument/hover", positionParams(LATE_URI, 2, 14))])[0];
}

function lateEditedDrains(): string[][] {
	return [
		initializeDrain(),
		frames([notification("textDocument/didOpen", openParams(LATE_URI, LATE_V1))]),
		frames([notification("textDocument/didChange", changeParams(LATE_URI, 2, LATE_V2))]).concat([lateHover("7")]),
	];
}

test "a request that fails outside its handler answers InternalError with its id and the next request is served" {
	for (const id of ["2", "\"q2\""]) {
		const drains = [initializeDrain(), frames([notification("textDocument/didOpen", openParams(LATE_URI, LATE_V1))]), [lateHover(id)], [lateHover("3")]];
		const chunks: string[] = [];
		for (const drain of drains) chunks.push(drain.join(""));
		const wire = createMemoryWire(chunks);
		const inner = memoryTransport(wire);
		const refused = [false];
		const io: LspTransport = {
			readLine: inner.readLine,
			readBytes: inner.readBytes,
			hasBufferedData: inner.hasBufferedData,
			write: (out: string): void => {
				if (!refused[0] && out.contains(`"id":${id},`)) {
					refused[0] = true;
					throw new Error("write refused");
				}
				inner.write(out);
			},
		};
		const exitCode = lspServe(io);
		const r = lspTranscript(wire.output, exitCode, wire.nextChunk);
		assert refused[0], id;
		assert wire.output.contains(`"id":${id},"error":{"code":${INTERNAL_ERROR}`), wire.output;
		assert hoverOf(r, 3).indexOf("int32", 0) >= 0;
	}
}

test "a request cancelled while its check runs stops there and answers RequestCancelled" {
	for (const probe of [2, 4]) {
		const r = lateReplay(lateEditedDrains(), frames([notification("$/cancelRequest", "{\"id\":7}")]).concat([lateHover("8")]), probe);
		assert r.exitCode == 0;
		assert errorCodeOf(r, 7) == -32800;
		assert hoverOf(r, 8).indexOf("string", 0) >= 0;
	}
}

test "an auto-fired request stopped by a later edit answers ContentModified and the next request reads the new text" {
	const hint = frames([request("7", "textDocument/inlayHint", "{\"textDocument\":{\"uri\":\"" + LATE_URI + "\"},\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":3,\"character\":0}}}")]);
	const drains = lateEditedDrains();
	drains[2] = frames([notification("textDocument/didChange", changeParams(LATE_URI, 2, LATE_V2))]).concat(hint);
	const late = frames([notification("textDocument/didChange", changeParams(LATE_URI, 3, LATE_V3))]).concat([lateHover("8")]);
	const r = lateReplay(drains, late, 2);
	assert r.exitCode == 0;
	assert errorCodeOf(r, 7) == -32801;
	assert hoverOf(r, 8).indexOf("boolean", 0) >= 0;
}

test "a hover stopped by a later edit is retried in order and the edit is checked once" {
	const late = frames([notification("textDocument/didChange", changeParams(LATE_URI, 3, LATE_V3))]).concat([lateHover("8")]);
	const r = lateReplay(lateEditedDrains(), late, 2);
	assert r.exitCode == 0;
	assert hoverOf(r, 7).indexOf("string", 0) >= 0;
	assert hoverOf(r, 8).indexOf("boolean", 0) >= 0;
	assert publishesOf(r, LATE_URI) == "[] []";
}

test "pending diagnostics stopped by a later edit are published once, for the last text" {
	const drains = [
		initializeDrain(),
		frames([notification("textDocument/didOpen", openParams(LATE_URI, LATE_V1))]),
		frames([notification("textDocument/didChange", changeParams(LATE_URI, 2, LATE_V2))]),
	];
	const late = frames([notification("textDocument/didChange", changeParams(LATE_URI, 3, LATE_WRONG))]);
	const r = lateReplay(drains, late, 2);
	assert r.exitCode == 0;
	assert publishesOf(r, LATE_URI) == "[] [2:28 Type 'string' is not assignable to type 'int32']";
}

test "dependents stopped while checked are published after the next batch, unchanged ones not at all" {
	const depUri = "file:///lsp-late/b.ms";
	const userUri = "file:///lsp-late/user.ms";
	const good = "export function foo(): int32 { return 1; }\n";
	const bad = "export function foo(): string { return \"x\"; }\n";
	const user = "import { foo } from \"./b\";\nexport const x: int32 = foo();\n";
	const drains = [
		initializeDrain(),
		frames([notification("textDocument/didOpen", openParams(depUri, good))]),
		frames([notification("textDocument/didOpen", openParams(userUri, user))]),
		frames([notification("textDocument/didChange", changeParams(depUri, 2, bad))]),
	];
	const late = frames([notification("textDocument/didChange", changeParams(depUri, 3, good))]);
	const r = lateReplay(drains, late, 3);
	assert r.exitCode == 0;
	assert publishesOf(r, userUri) == "[]";
	assert publishesOf(r, depUri) == "[] [] []";
}

function dependentChecksAfterLeafEdit(db: TransAmDb, root: string, leaf: string): int32 {
	const before = db.cache.recomputed[TaQueryKind.TypeCheck as int32];
	dbSetFileText(db, `${root}/leaf.ms`, leaf);
	if (!checkDependentsUnlessStopped(db, `${root}/leaf.ms`)) return -1;
	return db.cache.recomputed[TaQueryKind.TypeCheck as int32] - before;
}

test "a dependency edit checks only the open dependents, and an error still reaches them through a closed one" {
	const root = "/lsp-open-dependents";
	const state = createServerState();
	const db = state.db;
	dbSetFileText(db, `${root}/leaf.ms`, "export function n(): int32 { return 1; }\n");
	dbSetFileText(db, `${root}/mid.ms`, "export { n } from \"./leaf\";\n");
	dbSetFileText(db, `${root}/top.ms`, "import { n } from \"./mid\";\nexport const t: int32 = n();\n");
	markDocumentOpen(`${root}/top.ms`);
	try {
		dbTypeCheck(db, `${root}/top.ms`);
		assert dependentChecksAfterLeafEdit(db, root, "export function n(): string { return \"x\"; }\n") == 1;
		const wire = buildTransitiveDiagnosticsWire(db, `${root}/leaf.ms`);
		assert wire.indexOf("lsp-open-dependents/top.ms", 0) >= 0;
		assert wire.indexOf("is not assignable to type 'int32'", 0) >= 0;
		assert wire.indexOf("lsp-open-dependents/mid.ms", 0) < 0;
		markDocumentOpen(`${root}/mid.ms`);
		assert dependentChecksAfterLeafEdit(db, root, "export function n(): int32 { return 2; }\n") == 2;
		const opened = buildTransitiveDiagnosticsWire(db, `${root}/leaf.ms`);
		assert opened.indexOf("lsp-open-dependents/mid.ms", 0) >= 0;
	} finally {
		markDocumentClosed(`${root}/top.ms`);
		markDocumentClosed(`${root}/mid.ms`);
	}
}

test "navigation reports a broken project config instead of treating it as inferred" {
	const state = createServerState();
	state.root = "/broken-project";
	state.entries.set(state.root, Result.err("build.ms: broken project config"));
	for (const method of ["textDocument/references", "textDocument/rename", "textDocument/completion"]) {
		const scope = navigationScope(state, method);
		assert !scope.ok;
		assert scope.error == "build.ms: broken project config";
	}
	state.entries.set(state.root, Result.ok(""));
	const inferred = navigationScope(state, "textDocument/references");
	assert inferred.ok && inferred.value == null;
	const inferredCompletion = navigationScope(state, "textDocument/completion");
	assert inferredCompletion.ok && inferredCompletion.value == null;
}

test "a completion is rooted at the configured entry module, and an entry that resolves to no module is reported" {
	const state = createServerState();
	state.root = "/entry-project";
	dbSetFileText(state.db, "/entry-project/app.ms", "export const appValue = 1;\n");
	state.entries.set(state.root, Result.ok("./app"));
	const configured = navigationScope(state, "textDocument/completion");
	assert configured.ok && configured.value != null && configured.value.length == 1;
	assert configured.value![0] == "/entry-project/app.ms";
	state.entries.set(state.root, Result.ok("./missing"));
	for (const method of ["textDocument/references", "textDocument/completion"]) {
		const scope = navigationScope(state, method);
		assert !scope.ok;
		assert scope.error.indexOf("build.ms entry './missing' resolves to no module under /entry-project", 0) >= 0;
	}
	const hover = navigationScope(state, "textDocument/hover");
	assert hover.ok && hover.value == null;
}

const IDENTITY_SHAPES = "export class Box {\n\tv: int32;\n\tconstructor(v: int32) {\n\t\tthis.v = v;\n\t}\n}\nexport class Holder<T> {\n\titem: T;\n\tconstructor(item: T) {\n\t\tthis.item = item;\n\t}\n}\nexport function takeBox(b: Box): int32 {\n\treturn b.v;\n}\n";
const IDENTITY_MAKERS = "import { Box, Holder } from \"./shapes\";\nexport function mkBox(): Box {\n\treturn new Box(4);\n}\nexport function mkHolder(): Holder<Box> {\n\treturn new Holder<Box>(new Box(5));\n}\nexport function readBox(b: Box): int32 {\n\treturn b.v;\n}\n";
const IDENTITY_USER = "import { Box, Holder, takeBox } from \"./shapes\";\nconst b: Box = mkBox();\nconst h: Holder<Box> = mkHolder();\nconsole.log(takeBox(b) + readBox(new Box(7)) + h.item.v);\n";

function identityProject(name: string): string {
	const dir = `${tmpDir()}/mscLspIdentity/${name}-${Date.now()}-${Math.random()}`;
	if (!ensureDir(dir).ok) throw new Error("cannot create identity fixture " + dir);
	const root = realpath(dir).replaceAll("\\", "/");
	const files = [
		["build.ms", "const config = { globalImports: [\"./makers\"] };\nexport default config;\n"],
		["makers.ms", IDENTITY_MAKERS],
		["shapes.ms", IDENTITY_SHAPES],
	];
	for (const file of files) {
		if (!writeFile(root + "/" + file[0], file[1]).ok) throw new Error("cannot write identity fixture " + file[0]);
	}
	return root;
}

test "completion then rename leaves the class a build.ms global import returns the class its importer names" {
	const dir = identityProject("completionThenRename");
	const use = projectUri(dir) + "use.ms";
	const at = positionParams(use, 1, 16);
	try {
		const r = replay([
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(use, IDENTITY_USER))]),
			frames([
				request("\"q1\"", "textDocument/completion", at),
				request("\"q2\"", "textDocument/rename", at.byteSlice(0, at.byteLength - 1) + ",\"newName\":\"renamed\"}"),
			]),
			frames([notification("textDocument/didChange", changeParams(use, 2, IDENTITY_USER + "// edited\n"))]),
		]);
		assert r.exitCode == 0;
		assert publishesOf(r, use) == "[] []";
	} finally {
		removeAll(dir);
	}
}

test "opening the module a global import bound but never checked, after an edit, keeps the class its importer names" {
	const dir = identityProject("editThenOpenDependency");
	const base = projectUri(dir);
	const use = base + "use.ms";
	try {
		const r = replay([
			initializeDrain(),
			frames([notification("textDocument/didOpen", openParams(use, IDENTITY_USER))]),
			frames([notification("textDocument/didChange", changeParams(use, 2, IDENTITY_USER + "// edited\n"))]),
			frames([notification("textDocument/didOpen", openParams(base + "shapes.ms", IDENTITY_SHAPES))]),
			frames([notification("textDocument/didChange", changeParams(use, 3, IDENTITY_USER + "// edited twice\n"))]),
		]);
		assert r.exitCode == 0;
		assert publishesOf(r, use) == "[] [] []";
	} finally {
		removeAll(dir);
	}
}

test "a stream that ends on anything but a clean close exits 1" {
	assert streamExitCode(FrameEnd.Closed) == 0;
	assert streamExitCode(FrameEnd.Truncated) == 1;
	assert streamExitCode(FrameEnd.EmptyBody) == 1;
}

const CANCEL_URI = "file:///lspwire/cancelok.ms";

function renameErrorAfter(drains: string[][]): string {
	const at = positionParams(CANCEL_URI, 1, 14);
	const r = replay([...drains, frames([
		request("\"q1\"", "textDocument/completion", positionParams(CANCEL_URI, 2, 17)),
		request("\"q2\"", "textDocument/rename", at.byteSlice(0, at.byteLength - 1) + ",\"newName\":\"renamed\"}"),
	])]);
	for (const m of r.messages) {
		if (hasKey(m, "id") && idKey(getDynamicField(m, "id")) == "s:q2") return hasKey(m, "error") ? getDynamicField(getDynamicField(m, "error"), "message").asString() : "";
	}
	return "no answer to q2";
}

test "a rename after a completion loaded the std modules answers its edits" {
	const opened = [initializeDrain(), frames([notification("textDocument/didOpen", openParams(CANCEL_URI, "// x\nexport const value: int32 = 42;\nexport const w = value;"))])];
	const error = renameErrorAfter(opened);
	assert error == "", error;
}

test "a rename after cancelled requests and a completion answers its edits" {
	const found = lspScenarioByName("cancelled requests do not poison the checks after them");
	assert found.ok;
	const drains = found.ok ? found.value.drains : [];
	const error = renameErrorAfter(drains);
	assert error == "", error;
}
