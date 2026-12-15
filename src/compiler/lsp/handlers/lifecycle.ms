// LSP Lifecycle Handlers + Dispatch Router + Tests
// handleInitialize, handleDidOpen, handleDidChange, handleDidClose, lspDispatch

import {
	TransAmDb, createTransAmDb, dbSetFileText, dbParse, dbTypeCheck, dbCheckIsCurrent, dbSetEditorOpen,
	getFileId, getFilePath, recordModuleImport, isProbedAbsent,
	cacheGet, createQueryKey, TaQueryKind, getTransitiveDependents, dbResolveImport,
} from "../../transam/index";
import { lookupLocal } from "../../../checker/symbol";
import { lookupModuleCtx } from "../../../checker/instantiate";
import { typeDisplayName } from "../../../checker/types";
import { requestCancel, resetCancel } from "../../transam/cancel";
import { parseJson } from "std/serialize/json/parser";
import { stringify } from "std/serialize/json/stringify";
import { JsonKind, JsonValue } from "std/serialize/json/types";
import { getDynamicField, asString, asInt32 } from "std/serialize/json/accessors";
import { writeStderr } from "std/io";
import { readFile, writeFile, mkdir, remove, symlink } from "std/fs";
import { cwd, env, platform } from "std/process";
import { normalize } from "std/fs/path";
import { physicalPath } from "../../../utils/path";
import {
	lspJsonString, lspDecodeParams, lspJsonOf,
	lspResponse, lspNotification, lspFormatMessage, lspUriToPath,
	lspPathToUri, lspRequest, lspParseContentLength, lspErrorResponse, lspJsonItems
} from "../protocol";
import { lspFmtPublishDiagnostics, lspFmtDiagnostic } from "../format";
import { LineIndex, lineStart } from "../../../utils/sourceLines";
import { lspByteColumnIn } from "../position";
import {
	CompletionCache, ChangedFile, createCompletionCache, markFileChanged, drainChangedFiles,
	markDocumentOpen, markDocumentClosed, forgetChangedFile, isDocumentOpen, openDocuments,
	markDependentsStale, drainStaleDependents, lspReloadFromDisk, dbGetSource, lspDocumentParams, lspInvalidParams, LspTextDocumentIdentifier, lspEnsureFileLoaded, documentUri,
} from "./shared";
import {
	buildDiagnosticsJson, buildTransitiveDiagnosticsWire, recordImportsForFile,
	resetFormatOptions, resetLspTargetCache, forgetPublishedDiagnostics, recordPublishedDiagnostics,
} from "./diagnostics";
import { prebuildCompletionCache, forgetPrebuiltCompletion, handleCompletion, handleCompletionResolve } from "./completion";
import { handleDefinition } from "./definition";
import {
	handleHover,
	handleDocumentSymbol,
	handleSignatureHelp,
	handleInlayHint,
	handleReferences,
	handleDocumentHighlight,
	handleRename,
} from "./queries";
import { handleSemanticTokensFull } from "./semanticTokens";
import { handleCodeAction, handleFormatting, handleRangeFormatting, handleOnTypeFormatting } from "./formatting";


// ===== Deferred Diagnostics (post-drain) =====

export function checkDependentsUnlessStopped(db: TransAmDb, path: string): boolean {
	const fileId = getFileId(db.fileInput, path);
	if (fileId < 0) return true;
	for (const dep of getTransitiveDependents(db.moduleDeps, fileId)) {
		const depPath = getFilePath(db.fileInput, dep);
		if (depPath == "" || !isDocumentOpen(depPath)) continue;
		dbTypeCheck(db, depPath);
		if (db.cancelCtx.stoppedForInput) return false;
	}
	return true;
}

export function publishPendingDiagnostics(db: TransAmDb): string {
	const changed = drainChangedFiles();
	const stale = drainStaleDependents();
	let result = "";
	for (let i = 0; i < changed.length; i++) {
		const path = changed[i].path;
		const uri = changed[i].uri;
		try {
			const t0 = performance.now();
			dbTypeCheck(db, path);
			const t1 = performance.now();
			if (db.cancelCtx.stoppedForInput) {
				requeueDiagnostics(changed, i, stale, 0);
				return result;
			}
			prebuildCompletionCache(db, path, uri);
			const t2 = performance.now();
			const diagParams = recordPublishedDiagnostics(path, buildDiagnosticsJson(uri, db, path));
			result = result + lspFormatMessage(lspNotification("textDocument/publishDiagnostics", diagParams));
			const t3 = performance.now();
			if (!checkDependentsUnlessStopped(db, path)) {
				markDependentsStale(path);
				requeueDiagnostics(changed, i + 1, stale, 0);
				return result;
			}
			result = result + buildTransitiveDiagnosticsWire(db, path);
			const t4 = performance.now();
			writeStderr(`[LSP-CHANGE] ${path} check=${t1 - t0}ms cache=${t2 - t1}ms`
				+ ` diag=${t3 - t2}ms dependents=${t4 - t3}ms total=${t4 - t0}ms\n`);
		} catch (e) {
			writeStderr("[LSP] type check failed for " + path + ": " + e + "\n");
			const failedParams = recordPublishedDiagnostics(path, checkFailureDiagnostics(uri, e.message));
			result = result + lspFormatMessage(lspNotification("textDocument/publishDiagnostics", failedParams));
		}
	}
	for (let i = 0; i < stale.length; i++) {
		try {
			if (!checkDependentsUnlessStopped(db, stale[i])) {
				requeueDiagnostics(changed, changed.length, stale, i);
				return result;
			}
			result = result + buildTransitiveDiagnosticsWire(db, stale[i]);
		} catch (e) {
			writeStderr("[LSP] dependents check failed for " + stale[i] + ": " + e + "\n");
		}
	}
	return result;
}

export function checkFailureDiagnostics(uri: string, message: string): string {
	return lspFmtPublishDiagnostics(uri, `[${lspFmtDiagnostic(0, 0, 1, 1, `internal: type check failed: ${message}`, "metascript", 0, 0)}]`);
}

function requeueDiagnostics(changed: ChangedFile[], fromChanged: int32, stale: string[], fromStale: int32): void {
	for (let i = fromChanged; i < changed.length; i++) markFileChanged(changed[i].path, changed[i].uri);
	for (let i = fromStale; i < stale.length; i++) markDependentsStale(stale[i]);
}

// ===== Initialize =====

export function handleInitialize(id: string): string {
	const caps = "{\"capabilities\":{"
		+ "\"textDocumentSync\":1"
		+ ",\"hoverProvider\":true"
		+ ",\"completionProvider\":{\"triggerCharacters\":[\".\",\"/\"],\"resolveProvider\":true}"
		+ ",\"definitionProvider\":true"
		+ ",\"documentSymbolProvider\":true"
		+ ",\"signatureHelpProvider\":{\"triggerCharacters\":[\"(\",\",\"]}"
		+ ",\"inlayHintProvider\":true"
		+ ",\"referencesProvider\":true"
		+ ",\"documentHighlightProvider\":true"
		+ ",\"renameProvider\":true"
		+ ",\"documentFormattingProvider\":true"
		+ ",\"documentRangeFormattingProvider\":true"
		+ ",\"documentOnTypeFormattingProvider\":{\"firstTriggerCharacter\":\";\",\"moreTriggerCharacter\":[\"}\"]}"
		+ ",\"codeActionProvider\":{\"codeActionKinds\":[\"quickfix\",\"source.fixAll\"]}"
		+ ",\"semanticTokensProvider\":{\"legend\":{\"tokenTypes\":"
		+ "[\"namespace\",\"type\",\"class\",\"enum\",\"interface\",\"struct\","
		+ "\"typeParameter\",\"parameter\",\"variable\",\"property\","
		+ "\"enumMember\",\"event\",\"function\",\"method\",\"macro\","
		+ "\"keyword\",\"modifier\",\"comment\",\"string\",\"number\","
		+ "\"regexp\",\"operator\",\"decorator\"],"
		+ "\"tokenModifiers\":[\"declaration\",\"definition\",\"readonly\",\"static\",\"defaultLibrary\"]}"
		+ ",\"full\":true}"
		+ "}}";
	return lspResponse(id, caps);
}

// ===== Shutdown =====

export function handleShutdown(id: string): string {
	return lspResponse(id, "null");
}

// ===== Did Open =====

interface LspTextDocumentItem {
	uri: string;
	text: string;
}

interface LspDidOpenParams {
	textDocument: LspTextDocumentItem;
}

export function handleDidOpen(params: JsonValue, db: TransAmDb): string {
	const t0 = performance.now();
	const decoded = lspDecodeParams<LspDidOpenParams>(params);
	if (!decoded.ok) return lspInvalidParams("", "textDocument/didOpen", decoded.error);
	const uri = decoded.value.textDocument.uri;
	const text = decoded.value.textDocument.text;
	const path = lspUriToPath(uri);
	markDocumentOpen(path, uri);
	dbSetEditorOpen(db, path, true);

	dbSetFileText(db, path, text);
	const t1 = performance.now();
	const program = dbParse(db, path);
	const t2 = performance.now();
	recordImportsForFile(db, path, program);
	const t3 = performance.now();
	dbTypeCheck(db, path);
	if (db.cancelCtx.stoppedForInput) {
		markFileChanged(path, uri);
		return "";
	}
	const t4 = performance.now();
	prebuildCompletionCache(db, path, uri);
	const t5 = performance.now();
	const diagParams = recordPublishedDiagnostics(path, buildDiagnosticsJson(uri, db, path));
	const t6 = performance.now();
	writeStderr(`[LSP-OPEN] ${path} parse=${t2 - t1}ms imports=${t3 - t2}ms check=${t4 - t3}ms cache=${t5 - t4}ms diag=${t6 - t5}ms total=${t6 - t0}ms\n`);
	return lspNotification("textDocument/publishDiagnostics", diagParams);
}

// ===== Did Change =====

interface LspContentChange {
	text: string;
}

interface LspDidChangeParams {
	textDocument: LspTextDocumentIdentifier;
	contentChanges: LspContentChange[];
}

export function handleDidChange(params: JsonValue, db: TransAmDb): string {
	const decoded = lspDecodeParams<LspDidChangeParams>(params);
	if (!decoded.ok) return lspInvalidParams("", "textDocument/didChange", decoded.error);
	const uri = decoded.value.textDocument.uri;
	const entries = decoded.value.contentChanges;
	if (entries.length == 0) return "";
	const changes = entries[entries.length - 1].text;
	const path = lspUriToPath(uri);
	// Lightweight: update text + parse only. No type check on keystrokes.
	// Diagnostics publish post-drain via publishPendingDiagnostics().
	dbSetFileText(db, path, changes);
	const program = dbParse(db, path);
	recordImportsForFile(db, path, program);
	markFileChanged(path, uri);
	return "";
}

// ===== Did Close =====

export function handleDidClose(params: JsonValue, db: TransAmDb): string {
	const document = lspDocumentParams(params);
	if (!document.ok) return lspInvalidParams("", "textDocument/didClose", document.error);
	const uri = document.value.textDocument.uri;
	const path = lspUriToPath(uri);
	markDocumentClosed(path);
	dbSetEditorOpen(db, path, false);
	forgetPrebuiltCompletion(uri);
	forgetPublishedDiagnostics(path);
	forgetChangedFile(path);
	if (refreshFromDiskFindsItGone(db, path)) reresolveOpenDocuments(db);
	const diagParams = "{\"uri\":" + lspJsonString(uri) + ",\"diagnostics\":[]}";
	return lspNotification("textDocument/publishDiagnostics", diagParams);
}

const FILE_CREATED: int32 = 1;

interface LspFileEvent {
	uri: string;
	type: int32;
}

interface LspDidChangeWatchedFilesParams {
	changes: LspFileEvent[];
}

export function handleDidChangeWatchedFiles(params: JsonValue, db: TransAmDb): string {
	const decoded = lspDecodeParams<LspDidChangeWatchedFilesParams>(params);
	if (!decoded.ok) return lspInvalidParams("", "workspace/didChangeWatchedFiles", decoded.error);
	let presenceChanged = false;
	for (const change of decoded.value.changes) {
		const path = knownPathFor(db, lspUriToPath(change.uri));
		if (path == "" || isDocumentOpen(path)) continue;
		if (getFileId(db.fileInput, path) >= 0) {
			if (refreshFromDiskFindsItGone(db, path)) presenceChanged = true;
		} else if (change.type == FILE_CREATED) {
			presenceChanged = true;
			const probed = normalize(path);
			if (isProbedAbsent(db.fileInput, probed)) lspEnsureFileLoaded(db, probed);
		}
	}
	if (presenceChanged) {
		reresolveOpenDocuments(db);
	}
	return "";
}

function knownPathFor(db: TransAmDb, path: string): string {
	if (path == "" || getFileId(db.fileInput, path) >= 0) return path;
	const normalized = normalize(path);
	return getFileId(db.fileInput, normalized) >= 0 ? normalized : path;
}

function refreshFromDiskFindsItGone(db: TransAmDb, path: string): boolean {
	if (!lspReloadFromDisk(db, path)) return false;
	const lostItsFile = getFileId(db.fileInput, path) < 0;
	if (!lostItsFile) {
		recordImportsForFile(db, path, dbParse(db, path));
		markDependentsStale(path);
	}
	return lostItsFile;
}

function reresolveOpenDocuments(db: TransAmDb): void {
	for (const path of openDocuments()) {
		if (getFileId(db.fileInput, path) < 0) continue;
		recordImportsForFile(db, path, dbParse(db, path));
		markFileChanged(path, documentUri(path));
	}
}

interface LspDidChangeWatchedFilesClientCapabilities {
	dynamicRegistration: boolean | null;
}

interface LspWorkspaceClientCapabilities {
	didChangeWatchedFiles: LspDidChangeWatchedFilesClientCapabilities | null;
}

interface LspClientCapabilities {
	workspace: LspWorkspaceClientCapabilities | null;
}

export interface LspInitializeParams {
	capabilities: LspClientCapabilities;
}

export function decodeInitializeParams(params: JsonValue): Result<LspInitializeParams, string> {
	return lspDecodeParams<LspInitializeParams>(params);
}

export function clientSupportsWatchedFileRegistration(params: LspInitializeParams): boolean {
	const workspace = params.capabilities.workspace;
	const watchedFiles = workspace != null ? workspace.didChangeWatchedFiles : null;
	return watchedFiles != null && watchedFiles.dynamicRegistration == true;
}

export function watchedFilesRegistration(): string {
	let watchers = "";
	for (const glob of ["**/*.ms", "**/*.cms", "**/*.jms", "**/*.h"]) {
		if (watchers != "") {
			watchers = watchers + ",";
		}
		watchers = watchers + "{\"globPattern\":" + lspJsonString(glob) + "}";
	}
	const registration = "{\"id\":\"msc-watched-files\""
		+ ",\"method\":\"workspace/didChangeWatchedFiles\""
		+ ",\"registerOptions\":{\"watchers\":[" + watchers + "]}}";
	const params = "{\"registrations\":[" + registration + "]}";
	return lspRequest("\"msc/registerWatchedFiles\"", "client/registerCapability", params);
}

// ===== Did Save =====

export function handleDidSave(params: JsonValue): string {
	const document = lspDocumentParams(params);
	if (!document.ok) return lspInvalidParams("", "textDocument/didSave", document.error);
	const uri = document.value.textDocument.uri;
	const path = lspUriToPath(uri);
	// Reload format config when build.ms or msc.json is saved
	if (path.endsWith("/build.ms") || path.endsWith("/msc.json")) {
		resetFormatOptions();
		resetLspTargetCache();
	}
	return "";
}

// ===== Dispatch =====

export const METHOD_NOT_FOUND: int32 = -32601;

export function lspDispatch(method: string, id: string, params: JsonValue, db: TransAmDb, cache: CompletionCache, scope: string[] | null = null): string {
	return match (method) {
		"initialize" => handleInitialize(id),
		"shutdown" => handleShutdown(id),
		"textDocument/didOpen" => handleDidOpen(params, db),
		"textDocument/didChange" => handleDidChange(params, db),
		"textDocument/didClose" => handleDidClose(params, db),
		"textDocument/didSave" => handleDidSave(params),
		"workspace/didChangeWatchedFiles" => handleDidChangeWatchedFiles(params, db),
		"textDocument/hover" => handleHover(id, params, db),
		"textDocument/completion" => handleCompletion(id, params, db, cache, scope),
		"completionItem/resolve" => handleCompletionResolve(id, params, db),
		"textDocument/definition" => handleDefinition(id, params, db),
		"textDocument/documentSymbol" => handleDocumentSymbol(id, params, db),
		"textDocument/signatureHelp" => handleSignatureHelp(id, params, db),
		"textDocument/inlayHint" => handleInlayHint(id, params, db),
		"textDocument/references" => handleReferences(id, params, db, scope),
		"textDocument/documentHighlight" => handleDocumentHighlight(id, params, db),
		"textDocument/rename" => handleRename(id, params, db, scope),
		"textDocument/semanticTokens/full" => handleSemanticTokensFull(id, params, db),
		"textDocument/formatting" => handleFormatting(id, params, db),
		"textDocument/rangeFormatting" => handleRangeFormatting(id, params, db),
		"textDocument/onTypeFormatting" => handleOnTypeFormatting(id, params, db),
		"textDocument/codeAction" => handleCodeAction(id, params, db),
		"$/cancelRequest" => {
			return "";
		},
		_ => {
			return id == "" ? "" : lspErrorResponse(id, METHOD_NOT_FOUND, "MethodNotFound: " + method);
		},
	};
}

// ===== Tests =====

function testDb(uri: string, source: string): TransAmDb {
	const db = createTransAmDb();
	const path = lspUriToPath(uri);
	dbSetFileText(db, path, source);
	return db;
}

function testCache(): CompletionCache {
	return createCompletionCache();
}

test "returns capabilities" {
	const r = handleInitialize("1");
	assert lspJsonOf(r).jsonrpc.asString() == "2.0";
	assert lspJsonOf(r).id.asInt32(-1) == 1;
	assert lspJsonOf(r).result.kind == JsonKind.Object;
}

test "returns null result" {
	const r = handleShutdown("2");
	assert lspJsonOf(r).id.asInt32(-1) == 2;
}

test "clean source has no diagnostics" {
	const db = testDb("file:///test.ms", "const x = 1;");
	const diags = buildDiagnosticsJson("file:///test.ms", db, lspUriToPath("file:///test.ms"));
	assert lspJsonOf(diags).uri.asString() == "file:///test.ms";
}

test "a type check that throws publishes one error naming it, not a clean file" {
	const params = checkFailureDiagnostics("file:///crash.ms", "boom");
	assert lspJsonOf(params).uri.asString() == "file:///crash.ms";
	assert params.includes("\"diagnostics\":[{\"range\":{\"start\":{\"line\":0,\"character\":0}"), params;
	assert params.includes("\"severity\":1,\"source\":\"metascript\",\"message\":\"internal: type check failed: boom\"}]"), params;
}

test "a type check failure keeps quotes and newlines of its message as JSON escapes" {
	const params = checkFailureDiagnostics("file:///crash.ms", "slot \"x\"\nbroke");
	assert params.includes("\"message\":\"internal: type check failed: slot \\\"x\\\"\\nbroke\"}]"), params;
}

test "actor static without readonly is reported" {
	const db = testDb("file:///test.ms", "actor A {\n\tstatic n: int32 = 0;\n\tping(): int32 { return 1; }\n}\n");
	const diags = buildDiagnosticsJson("file:///test.ms", db, lspUriToPath("file:///test.ms"));
	assert diags.indexOf("must be 'static readonly'") >= 0;
}

test "initialize" {
	const db = createTransAmDb();
	const r = lspDispatch("initialize", "1", lspJsonOf("{}"), db, testCache());
	assert lspJsonOf(r).id.asInt32(-1) == 1;
}

test "shutdown" {
	const db = createTransAmDb();
	const r = lspDispatch("shutdown", "2", lspJsonOf("{}"), db, testCache());
	assert lspJsonOf(r).id.asInt32(-1) == 2;
}

test "unknown method with id answers MethodNotFound" {
	const db = createTransAmDb();
	const r = lspDispatch("unknown/method", "3", lspJsonOf("{}"), db, testCache());
	assert lspJsonOf(r).id.asInt32(-1) == 3;
	assert lspJsonOf(r).error.code.asInt32(-1) == -32601, r;
}

test "unknown notification" {
	const db = createTransAmDb();
	const r = lspDispatch("$/unknownNotification", "", lspJsonOf("{}"), db, testCache());
	assert r == "";
}

// line 4 is inside the if block, line 6 after it, both inside run
const LOCALS = "function run(count: int32): void {\n\tconst outer = 1;\n\tif (count > 0) {\n\t\tconst inner = 2;\n\t\t\n\t}\n\t\n}\nconst after = 3;\n";

// As a session does after each check, the file-wide list is prebuilt before the request.
function localsComplete(source: string, line: int32, character: int32): string {
	const db = testDb("file:///locals.ms", source);
	prebuildCompletionCache(db, lspUriToPath("file:///locals.ms"), "file:///locals.ms");
	const params = `{"textDocument":{"uri":"file:///locals.ms"},"position":{"line":${line},"character":${character}}}`;
	return handleCompletion("12", lspJsonOf(params), db, testCache());
}

test "completion lists the parameters and locals of every scope around the cursor" {
	const r = localsComplete(LOCALS, 4, 2);
	assert r.indexOf("\"label\":\"inner\"") >= 0;
	assert r.indexOf("\"label\":\"outer\"") >= 0;
	assert r.indexOf("\"label\":\"count\"") >= 0;
}

test "completion of a typed prefix lists the matching locals" {
	const r = localsComplete(LOCALS.replace("\t\t\n", "\t\tout\n"), 4, 5);
	assert r.indexOf("\"label\":\"outer\"") >= 0;
	assert r.indexOf("\"label\":\"count\"") < 0;
}

test "completion after a block no longer lists the block's locals" {
	const r = localsComplete(LOCALS, 6, 1);
	assert r.indexOf("\"label\":\"outer\"") >= 0;
	assert r.indexOf("\"label\":\"inner\"") < 0;
}

test "completion dispatch" {
	const db = testDb("file:///test.ms", "const abc = 1;\nconst abd = 2;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":1,\"character\":3}}";
	const r = lspDispatch("textDocument/completion", "10", lspJsonOf(params), db, testCache());
	assert lspJsonOf(r).id.asInt32(-1) == 10;
	assert r.length > 0;
}

test "definition dispatch" {
	const db = testDb("file:///test.ms", "const myVar = 42;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":0,\"character\":6}}";
	const r = lspDispatch("textDocument/definition", "11", lspJsonOf(params), db, testCache());
	assert lspJsonOf(r).id.asInt32(-1) == 11;
	assert r.length > 0;
}

test "returns completion items" {
	const db = testDb("file:///test.ms", "const abc = 1;\nconst abd = 2;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":1,\"character\":0}}";
	const r = handleCompletion("5", lspJsonOf(params), db, testCache());
	assert lspJsonOf(r).id.asInt32(-1) == 5;
	assert r.length > 50;
}

test "unknown doc returns empty" {
	const db = createTransAmDb();
	const params = "{\"textDocument\":{\"uri\":\"file:///nope.ms\"},\"position\":{\"line\":0,\"character\":0}}";
	const r = handleCompletion("6", lspJsonOf(params), db, testCache());
	assert lspJsonOf(r).id.asInt32(-1) == 6;
}

test "completion cache reuses scope candidates on prefix extend" {
	const db = testDb("file:///test.ms", "const abc = 1;\nconst abd = 2;");
	const cache = testCache();
	const params1 = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":1,\"character\":2}}";
	handleCompletion("9", lspJsonOf(params1), db, cache);
	const r1 = handleCompletion("10", lspJsonOf(params1), db, cache);
	assert cache.items.length > 0;
	assert cache.uri == "file:///test.ms";
	const snapshot = cache.snapshot;
	assert snapshot != null && cache.scopeCandidates.length > 0;
	const firstCandidate = cache.scopeCandidates[0];
	const params2 = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":1,\"character\":3}}";
	const r2 = handleCompletion("11", lspJsonOf(params2), db, cache);
	assert r2.length > 0;
	assert cache.snapshot != null;
	assert cache.snapshot.check == snapshot.check && cache.snapshot.revision == snapshot.revision;
	assert cache.scopeCandidates[0] == firstCandidate;
}

test "completion cache miss on different line" {
	const db = testDb("file:///test.ms", "const abc = 1;\nconst abd = 2;\nconst xyz = 3;");
	const cache = testCache();
	const params1 = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":1,\"character\":2}}";
	handleCompletion("10", lspJsonOf(params1), db, cache);
	const cachedLine = cache.line;
	const params2 = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":2,\"character\":2}}";
	handleCompletion("11", lspJsonOf(params2), db, cache);
	assert cache.line != cachedLine;
}

test "member access completion returns struct fields" {
	const src = "interface Foo {\n\tx: number;\n\ty: string;\n}\nconst f: Foo = { x: 1, y: \"hi\" };\nf.";
	const db = testDb("file:///test.ms", src);
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":5,\"character\":2}}";
	const r = handleCompletion("20", lspJsonOf(params), db, testCache());
	assert lspJsonOf(r).id.asInt32(-1) == 20;
	assert r.indexOf("\"label\":\"x\"") >= 0;
	assert r.indexOf("\"label\":\"y\"") >= 0;
	assert r.indexOf("\"detail\":\"number\"") >= 0;
	assert r.indexOf("\"detail\":\"string\"") >= 0;
}

test "returns location for known symbol" {
	const db = testDb("file:///test.ms", "const myVar = 42;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":0,\"character\":6}}";
	const r = handleDefinition("7", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 7;
	assert r.length > 0;
}

test "unknown doc returns null" {
	const db = createTransAmDb();
	const params = "{\"textDocument\":{\"uri\":\"file:///nope.ms\"},\"position\":{\"line\":0,\"character\":0}}";
	const r = handleDefinition("8", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 8;
}

test "unknown position returns null result" {
	const db = testDb("file:///test.ms", "const x = 1;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":99,\"character\":0}}";
	const r = handleDefinition("9", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 9;
}

test "definition inside template literal" {
	const src = "const myName = \"world\";\nconst msg = `hello ${myName}`;";
	const db = testDb("file:///test.ms", src);
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":1,\"character\":21}}";
	const r = handleDefinition("50", lspJsonOf(params), db);
	assert r.indexOf("\"line\":0") >= 0;
	assert r.indexOf("\"character\":6") >= 0;
}

test "definition on param inside template literal" {
	const src = "function fmt(expected: string): string {\n\treturn `Expected ${expected}!`;\n}";
	const db = testDb("file:///test.ms", src);
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":1,\"character\":22}}";
	const r = handleDefinition("51", lspJsonOf(params), db);
	assert r.indexOf("\"line\":0") >= 0;
	assert r.indexOf("\"character\":13") >= 0;
}

test "definition on JSX component tag jumps to its function" {
	const src = "function Counter(): number { return 0; }\nconst v = <Counter/>;";
	const db = testDb("file:///test.ms", src);
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":1,\"character\":12}}";
	const r = handleDefinition("60", lspJsonOf(params), db);
	assert r.indexOf("\"line\":0") >= 0;
}

test "definition on nested JSX component tag resolves" {
	// line2: const v = <Outer><Inner/></Outer>;  Inner at chars 18-22
	const src = "function Outer(): number { return 0; }\nfunction Inner(): number { return 1; }\nconst v = <Outer><Inner/></Outer>;";
	const db = testDb("file:///test.ms", src);
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":2,\"character\":19}}";
	const r = handleDefinition("61", lspJsonOf(params), db);
	assert r.indexOf("\"line\":1") >= 0;
}

test "definition on member JSX tag <Foo.Bar/> resolves base" {
	// line1: const v = <Foo.Bar/>;  Foo at chars 11-13
	const src = "function Foo(): number { return 0; }\nconst v = <Foo.Bar/>;";
	const db = testDb("file:///test.ms", src);
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":1,\"character\":12}}";
	const r = handleDefinition("62", lspJsonOf(params), db);
	assert r.indexOf("\"line\":0") >= 0;
}

test "definition on lowercase JSX tag does not resolve (platform string)" {
	// `function div` exists, but a lowercase tag is a platform string, NOT a component.
	const src = "function div(): number { return 0; }\nconst v = <div/>;";
	const db = testDb("file:///test.ms", src);
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":1,\"character\":12}}";
	const r = handleDefinition("63", lspJsonOf(params), db);
	assert r.indexOf("\"line\":0") < 0;
}

test "definition on undefined JSX component does not crash" {
	const src = "const v = <Missing/>;";
	const db = testDb("file:///test.ms", src);
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":0,\"character\":12}}";
	const r = handleDefinition("64", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 64;
}

test "definition on JSX tag with attributes resolves" {
	// line1: const v = <Btn id="x" disabled/>;  Btn at chars 11-13
	const src = "function Btn(): number { return 0; }\nconst v = <Btn id=\"x\" disabled/>;";
	const db = testDb("file:///test.ms", src);
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":1,\"character\":12}}";
	const r = handleDefinition("65", lspJsonOf(params), db);
	assert r.indexOf("\"line\":0") >= 0;
}

// Fixture modules on disk: html.ms declares IntrinsicElements, ui.ms is a JSX consumer with
// `export * as JSX` beside it, uiPlain.ms the same consumer without it, uiAlias.ms one whose
// JSX names `IntrinsicElements` as an alias of htmlNamed.ms's HtmlElements.
// cards.ms exports a component that a member tag `<Ui.Card>` names through `import * as Ui`.
const JSX_DIR = "src/test/fixtures/lsp/jsxNamespace";

function jsxMainUri(): string {
	return lspPathToUri(normalize(`${cwd()}/${JSX_DIR}/main.ms`));
}

// Opened as a client opens it, so the imports it names are recorded before the check.
function jsxDb(main: string): TransAmDb {
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(`{"textDocument":{"uri":${lspJsonString(jsxMainUri())},"text":${lspJsonString(main)}}}`), db);
	return db;
}

function jsxQuery(db: TransAmDb, line: int32, character: int32, definition: boolean): string {
	const params = `{"textDocument":{"uri":${lspJsonString(jsxMainUri())}},"position":{"line":${line},"character":${character}}}`;
	return definition ? handleDefinition("71", lspJsonOf(params), db) : handleHover("70", lspJsonOf(params), db);
}

// line 1: `const v: number = <a href="x" id="y"/>;` — a at 19, href at 21, id at 30
const JSX_AT_BOUNDARY = "import { view } from \"./ui\";\nconst v: number = <a href=\"x\" id=\"y\"/>;";

test "hover on a lowercase JSX tag shows its IntrinsicElements field doc from the consumer's JSX" {
	const r = jsxQuery(jsxDb(JSX_AT_BOUNDARY), 1, 19, false);
	assert r.indexOf("The anchor element.") >= 0;
	assert r.indexOf("developer.mozilla.org") >= 0;
}

test "hover on a JSX attribute shows the doc of the tag's attribute field" {
	assert jsxQuery(jsxDb(JSX_AT_BOUNDARY), 1, 21, false).indexOf("The URL the link points to.") >= 0;
}

test "hover on an inherited JSX attribute names and documents the interface that declares it" {
	const r = jsxQuery(jsxDb(JSX_AT_BOUNDARY), 1, 30, false);
	assert r.indexOf("GlobalAttrs.id") >= 0;
	assert r.indexOf("Unique id of the element.") >= 0;
}

test "definition on an inherited JSX attribute jumps to its field in the parent interface" {
	const r = jsxQuery(jsxDb(JSX_AT_BOUNDARY), 1, 30, true);
	assert r.indexOf("html.ms") >= 0;
	assert r.indexOf("\"line\":2") >= 0;
}

test "a JSX argument of an explicit macro call reads the macro module's JSX" {
	// line 1: `const w = ui(<a href="z"/>);` — a at 14, href at 16
	const db = jsxDb("import { ui } from \"./ui\";\nconst w = ui(<a href=\"z\"/>);");
	assert jsxQuery(db, 1, 14, false).indexOf("The anchor element.") >= 0;
	assert jsxQuery(db, 1, 16, false).indexOf("The URL the link points to.") >= 0;
}

test "an IntrinsicElements alias shows the field doc of the interface it names" {
	const r = jsxQuery(jsxDb("import { view } from \"./uiAlias\";\nconst v: number = <a href=\"x\" id=\"y\"/>;"), 1, 19, false);
	assert r.indexOf("HtmlElements.a") >= 0;
	assert r.indexOf("The anchor element.") >= 0;
}

// line 5: `const v: number = <Card title="x"/>;` — title at 24
const JSX_COMPONENT = "import { view } from \"./uiPlain\";\ninterface CardProps {\n\t/** The heading the card shows. */\n\ttitle: string;\n}\nfunction Card(props: CardProps): number { return 0; }\nconst v: number = <Card title=\"x\"/>;";

test "hover on a function component's JSX attribute shows its props field doc" {
	assert jsxQuery(jsxDb(JSX_COMPONENT), 6, 24, false).indexOf("The heading the card shows.") >= 0;
}

test "definition on a function component's JSX attribute jumps to its props field" {
	assert jsxQuery(jsxDb(JSX_COMPONENT), 6, 24, true).indexOf("\"line\":3") >= 0;
}

test "a consumer without a JSX export falls back to the JSX in scope" {
	const db = jsxDb("import { view } from \"./uiPlain\";\nimport * as JSX from \"./html\";\nconst v: number = <a href=\"x\" id=\"y\"/>;");
	assert jsxQuery(db, 2, 21, false).indexOf("The URL the link points to.") >= 0;
}

test "a lowercase JSX tag with no JSX namespace anywhere records nothing" {
	const db = jsxDb("import { view } from \"./uiPlain\";\nconst v: number = <a href=\"x\" id=\"y\"/>;");
	assert jsxQuery(db, 1, 21, false).indexOf("The URL") < 0;
}

test "hover on an inherited field read through a member access shows its declaring interface's doc" {
	// line 1: `function f(x: AnchorAttrs): string { return x.id; }` — id at 46
	const db = jsxDb("import { AnchorAttrs } from \"./html\";\nfunction f(x: AnchorAttrs): string { return x.id; }");
	assert jsxQuery(db, 1, 46, false).indexOf("Unique id of the element.") >= 0;
}

// line 5: `function f(p: P): number { return p.x; }` — x at 36
const ALIAS_BODY = "import { view } from \"./uiPlain\";\ntype P = {\n\t/** The x coordinate. */\n\tx: number;\n};\nfunction f(p: P): number { return p.x; }";

test "hover on a field declared in a type alias's object body shows its doc" {
	assert jsxQuery(jsxDb(ALIAS_BODY), 5, 36, false).indexOf("The x coordinate.") >= 0;
}

test "definition on a field declared in a type alias's object body jumps to the field" {
	assert jsxQuery(jsxDb(ALIAS_BODY), 5, 36, true).indexOf("\"line\":3") >= 0;
}

test "a field of an alias body declared in another module shows its doc and jumps there" {
	// line 1: `function f(p: Point): number { return p.y; }` — y at 40; html.ms declares it on line 14
	const db = jsxDb("import { Point } from \"./html\";\nfunction f(p: Point): number { return p.y; }");
	assert jsxQuery(db, 1, 40, false).indexOf("The y coordinate.") >= 0;
	const r = jsxQuery(db, 1, 40, true);
	assert r.indexOf("html.ms") >= 0;
	assert r.indexOf("\"line\":14") >= 0;
}

test "hover on a function component's JSX attribute typed by an alias body shows its doc" {
	// line 6: `const v: number = <Card title="x"/>;` — title at 24
	const main = "import { view } from \"./uiPlain\";\ntype CardProps = {\n\t/** The heading the card shows. */\n\ttitle: string;\n};\nfunction Card(props: CardProps): number { return 0; }\nconst v: number = <Card title=\"x\"/>;";
	assert jsxQuery(jsxDb(main), 6, 24, false).indexOf("The heading the card shows.") >= 0;
}

function jsxComplete(main: string, line: int32, character: int32): string {
	const params = `{"textDocument":{"uri":${lspJsonString(jsxMainUri())}},"position":{"line":${line},"character":${character}}}`;
	return handleCompletion("72", lspJsonOf(params), jsxDb(main), testCache());
}

// line 1: `const v: number = <a href="x" />;` — a at 19, href at 21, its value at 26..28, `/` at 30
const JSX_ANCHOR = "import { view } from \"./ui\";\nconst v: number = <a href=\"x\" />;";

test "completion among JSX attributes offers the props fields not written yet, with their docs" {
	const r = jsxComplete(JSX_ANCHOR, 1, 30);
	assert r.indexOf("\"label\":\"id\"") >= 0;
	assert r.indexOf("Unique id of the element.") >= 0;
	assert r.indexOf("\"label\":\"href\"") < 0;
}

test "completion on the JSX attribute being typed offers it again" {
	assert jsxComplete("import { view } from \"./ui\";\nconst v: number = <a hr />;", 1, 23).indexOf("The URL the link points to.") >= 0;
}

test "completion on a JSX tag offers the IntrinsicElements fields with their docs" {
	const r = jsxComplete(JSX_ANCHOR, 1, 20);
	assert r.indexOf("\"label\":\"a\"") >= 0;
	assert r.indexOf("The anchor element.") >= 0;
}

test "completion inside a JSX attribute value or the children offers no attributes" {
	assert jsxComplete(JSX_ANCHOR, 1, 27).indexOf("Unique id of the element.") < 0;
	assert jsxComplete("import { view } from \"./ui\";\nconst v: number = <a href=\"x\">t</a>;", 1, 30).indexOf("Unique id of the element.") < 0;
}

test "completion among an explicit macro call's JSX attributes reads the macro module's JSX" {
	// line 1: `const w = ui(<a href="z" />);` — `/` at 25
	assert jsxComplete("import { ui } from \"./ui\";\nconst w = ui(<a href=\"z\" />);", 1, 25).indexOf("Unique id of the element.") >= 0;
}

test "completion on a function component's JSX attribute offers its props fields" {
	assert jsxComplete(JSX_COMPONENT, 6, 29).indexOf("The heading the card shows.") >= 0;
}

test "completion on a JSX tag not closed yet offers the IntrinsicElements fields" {
	const r = jsxComplete("import { view } from \"./ui\";\nconst v: number = <a\nconst w = 1;", 1, 20);
	assert r.indexOf("The anchor element.") >= 0;
}

test "completion on an attribute of a JSX tag not closed yet offers the props fields" {
	assert jsxComplete("import { view } from \"./ui\";\nconst v: number = <a hr\nconst w = 1;", 1, 23).indexOf("The URL the link points to.") >= 0;
	assert jsxComplete("import { view } from \"./ui\";\nconst v: number = <a ", 1, 21).indexOf("Unique id of the element.") >= 0;
}

// line 3: `const v: number = <Ui.Card title="x" {...base} />;` — Ui at 19, Card at 22, title at 27, `/` at 47
const JSX_MEMBER = "import { view } from \"./uiPlain\";\nimport * as Ui from \"./cards\";\nconst base = { tone: \"x\" };\nconst v: number = <Ui.Card title=\"x\" {...base} />;";

test "a member JSX tag resolves to the namespace export it names" {
	const r = jsxQuery(jsxDb(JSX_MEMBER), 3, 23, true);
	assert r.indexOf("cards.ms") >= 0;
	assert r.indexOf("\"line\":6") >= 0;
}

test "an attribute of a member JSX tag shows the doc of the component's props field" {
	assert jsxQuery(jsxDb(JSX_MEMBER), 3, 28, false).indexOf("The heading the card shows.") >= 0;
}

test "completion among JSX attributes ranks optional fields and fields a spread gives after the rest" {
	const r = jsxComplete(JSX_MEMBER, 3, 46);
	assert r.indexOf("\"label\":\"title\"") < 0;
	assert completionItemOf(r, "size").indexOf("\"sortText\":\"12\"") >= 0;
	assert completionItemOf(r, "tone").indexOf("\"sortText\":\"13\"") >= 0;
}

function completionItemOf(response: string, label: string): string {
	const start = response.indexOf(`"label":"${label}"`);
	if (start < 0) return "";
	const next = response.indexOf("\"label\":", start + 1);
	return response.substring(start, next < 0 ? response.length : next);
}

test "completion after the dot of a member JSX tag offers the namespace's exports, not attributes" {
	const r = jsxComplete(JSX_MEMBER + "\nconst w: number = <Ui.", 4, 22);
	assert r.indexOf("\"label\":\"Card\"") >= 0;
	assert r.indexOf("\"label\":\"tone\"") < 0;
}

test "completion after the dot of a namespace import offers the module's exports" {
	const r = jsxComplete("import * as Ui from \"./cards\";\nconst f = Ui.", 1, 13);
	assert r.indexOf("\"label\":\"Card\"") >= 0;
	assert r.indexOf("\"label\":\"hash\"") < 0;
}

test "completion among JSX attributes with no JSX namespace anywhere offers nothing" {
	assert jsxComplete("import { view } from \"./uiPlain\";\nconst v: number = <a href=\"x\" />;", 1, 30).indexOf("\"label\"") < 0;
}

test "find references from a JSX tag finds the other usages" {
	const src = "function Counter(): number { return 0; }\nconst a = <Counter/>;\nconst b = <Counter/>;";
	const db = testDb("file:///test.ms", src);
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":1,\"character\":12},\"context\":{\"includeDeclaration\":true}}";
	const r = handleReferences("66", lspJsonOf(params), db);
	assert r.indexOf("\"line\":2") >= 0;
	assert r.indexOf("\"line\":0") >= 0;
}

test "rename a component updates its JSX tag occurrence" {
	const src = "function Counter(): number { return 0; }\nconst v = <Counter/>;";
	const db = testDb("file:///test.ms", src);
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":1,\"character\":12},\"newName\":\"Tally\"}";
	const r = handleRename("67", lspJsonOf(params), db);
	assert r.indexOf("\"line\":0") >= 0;
	assert r.indexOf("\"line\":1") >= 0;
}

test "returns symbols for file" {
	const db = testDb("file:///test.ms", "function foo() { return 1; }\nconst x = 1;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"}}";
	const r = handleDocumentSymbol("20", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 20;
	assert r.length > 60;
}

test "outline carries struct, macro and test blocks" {
	const src = "struct P { x: int32; }\nmacro twice(a: int32): int32 { return a; }\ntest \"it works\" { assert 1 === 1; }";
	const db = testDb("file:///outline.ms", src);
	const params = "{\"textDocument\":{\"uri\":\"file:///outline.ms\"}}";
	const r = handleDocumentSymbol("23", lspJsonOf(params), db);
	assert r.indexOf("\"kind\":23") >= 0;
	assert r.indexOf("\"name\":\"twice\"") >= 0;
	assert r.indexOf("\"name\":\"it works\"") >= 0;
}

test "unknown doc returns empty array" {
	const db = createTransAmDb();
	const params = "{\"textDocument\":{\"uri\":\"file:///nope.ms\"}}";
	const r = handleDocumentSymbol("21", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 21;
}

test "dispatch routes correctly" {
	const db = testDb("file:///test.ms", "const a = 1;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"}}";
	const r = lspDispatch("textDocument/documentSymbol", "22", lspJsonOf(params), db, testCache());
	assert lspJsonOf(r).id.asInt32(-1) == 22;
	assert r.length > 0;
}

test "returns signature for function" {
	const db = testDb("file:///test.ms", "function greet(name: string): void { }\ngreet(");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":1,\"character\":6}}";
	const r = handleSignatureHelp("30", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 30;
	assert r.length > 0;
}

test "unknown doc returns null sig" {
	const db = createTransAmDb();
	const params = "{\"textDocument\":{\"uri\":\"file:///nope.ms\"},\"position\":{\"line\":0,\"character\":0}}";
	const r = handleSignatureHelp("31", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 31;
}

test "dispatch routes sig help" {
	const db = testDb("file:///test.ms", "const x = 1;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":0,\"character\":0}}";
	const r = lspDispatch("textDocument/signatureHelp", "32", lspJsonOf(params), db, testCache());
	assert lspJsonOf(r).id.asInt32(-1) == 32;
}

test "signature help picks matching enum-literal overload" {
	// Three signatures: K.A, K.B, and the wide impl. Calling f(K.B) should
	// pick the K.B signature (activeSignature=1 — primary is K.A at index 0).
	const src = "enum K { A, B }\n"
		+ "function f(k: K.A): string;\n"
		+ "function f(k: K.B): string;\n"
		+ "function f(k: K): string { return \"\"; }\n"
		+ "const x = f(K.B);\n";
	const db = testDb("file:///ovlsig.ms", src);
	const params = "{\"textDocument\":{\"uri\":\"file:///ovlsig.ms\"},\"position\":{\"line\":4,\"character\":15}}";
	const r = handleSignatureHelp("40", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 40;
	assert r.indexOf("\"activeSignature\":1", 0) >= 0;
}

test "phase 5: sig help narrows on object literal arg via Pass-2 commit" {
	// Two-pass overload resolution: arg[0] = K.B EnumLiteral discriminates
	// between the two specific overloads, and Pass 2 re-checks the context-
	// sensitive object literal against the winner's struct param. Sig help
	// should report activeSignature=1 (the K.B overload) while the cursor
	// is inside the {} literal.
	const src = "enum K { A, B }\n"
		+ "function g(k: K.A, d: { x: number }): number;\n"
		+ "function g(k: K.B, d: { y: string }): number;\n"
		+ "function g(k: K, d: { x: number } | { y: string }): number { return 0; }\n"
		+ "const r = g(K.B, { y: \"hi\" });\n";
	const db = testDb("file:///phase5sig.ms", src);
	// Cursor inside the `{` object literal at line 4 (0-indexed), after "{ "
	const params = "{\"textDocument\":{\"uri\":\"file:///phase5sig.ms\"},\"position\":{\"line\":4,\"character\":20}}";
	const r = handleSignatureHelp("41", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 41;
	assert r.indexOf("\"activeSignature\":1", 0) >= 0;
}

// ===== Phase 5/6 end-to-end on real example files =====

function loadExample(relPath: string): string {
	const r = readFile(relPath);
	return r.ok ? r.value : "";
}

// An example file is "clean" if its diagnostics contain no error-severity
// entries (severity 1). Format-violation hints (severity 4) are emitted
// because testDb doesn't load the project's build.ms which sets useTabs=true,
// so the default useTabs=false flags our tab-indented examples. Those are
// cosmetic and unrelated to Phase 5/6 narrowing correctness.
function hasNoErrors(diags: string): boolean {
	return diags.indexOf("\"severity\":1", 0) < 0;
}

test "phase 5: src/test/fixtures/lsp/phase5Overloads.ms type-checks cleanly" {
	const src = loadExample("src/test/fixtures/lsp/phase5Overloads.ms");
	assert src.length > 0;
	const uri = "file:///ex-phase5ovl.ms";
	const db = testDb(uri, src);
	const diags = buildDiagnosticsJson(uri, db, lspUriToPath(uri));
	assert hasNoErrors(diags);
}

test "phase 6: src/test/fixtures/lsp/phase6AliasedCond.ms type-checks cleanly" {
	const src = loadExample("src/test/fixtures/lsp/phase6AliasedCond.ms");
	assert src.length > 0;
	const uri = "file:///ex-phase6alias.ms";
	const db = testDb(uri, src);
	const diags = buildDiagnosticsJson(uri, db, lspUriToPath(uri));
	assert hasNoErrors(diags);
}

test "phase 6: src/test/fixtures/lsp/phase6Assignment.ms type-checks cleanly" {
	const src = loadExample("src/test/fixtures/lsp/phase6Assignment.ms");
	assert src.length > 0;
	const uri = "file:///ex-phase6assign.ms";
	const db = testDb(uri, src);
	const diags = buildDiagnosticsJson(uri, db, lspUriToPath(uri));
	assert hasNoErrors(diags);
}

test "phase 6: src/test/fixtures/lsp/phase6TypePredicate.ms type-checks cleanly" {
	const src = loadExample("src/test/fixtures/lsp/phase6TypePredicate.ms");
	assert src.length > 0;
	const uri = "file:///ex-phase6pred.ms";
	const db = testDb(uri, src);
	const diags = buildDiagnosticsJson(uri, db, lspUriToPath(uri));
	assert hasNoErrors(diags);
}

test "outline: src/test/fixtures/lsp/outlineKinds.ms type-checks cleanly" {
	const src = loadExample("src/test/fixtures/lsp/outlineKinds.ms");
	assert src.length > 0;
	const uri = "file:///ex-outline.ms";
	const db = testDb(uri, src);
	const diags = buildDiagnosticsJson(uri, db, lspUriToPath(uri));
	assert hasNoErrors(diags);
}

test "outline: src/test/fixtures/lsp/outlineKinds.ms reports every decl kind" {
	const src = loadExample("src/test/fixtures/lsp/outlineKinds.ms");
	assert src.length > 0;
	const uri = "file:///ex-outline2.ms";
	const db = testDb(uri, src);
	const params = "{\"textDocument\":{\"uri\":\"" + uri + "\"}}";
	const r = handleDocumentSymbol("24", lspJsonOf(params), db);
	assert r.indexOf("\"name\":\"Vec2\"") >= 0;
	assert r.indexOf("\"name\":\"puts\"") >= 0;
	assert r.indexOf("\"name\":\"twice\"") >= 0;
	assert r.indexOf("\"name\":\"x\"") >= 0;
	assert r.indexOf("\"name\":\"scale doubles both axes\"") >= 0;
}

test "phase 5: sig help on src/test/fixtures/lsp/phase5Overloads.ms narrows to Square" {
	// Inside `area(Kind.Square, { side: 5 })` the cursor inside the object
	// literal should report activeSignature = 1 (Square is the 2nd specific
	// overload; Circle is 0). Line 30 (0-indexed) col 32 — just after `{ `.
	const src = loadExample("src/test/fixtures/lsp/phase5Overloads.ms");
	assert src.length > 0;
	const uri = "file:///ex-phase5ovlsig.ms";
	const db = testDb(uri, src);
	const params = "{\"textDocument\":{\"uri\":\"file:///ex-phase5ovlsig.ms\"},\"position\":{\"line\":30,\"character\":32}}";
	const r = handleSignatureHelp("100", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 100;
	assert r.indexOf("\"activeSignature\":1", 0) >= 0;
}

// ===== Phase 5 hover: overload-aware callee signature =====
//
// Regression guard for the "hover on `area(Kind.Square, ...)` shows Circle"
// bug. Root cause: the symRecord for the callee identifier points at the
// PRIMARY sym (so find-references sees every call site). Hover for an
// overloaded call needs the RESOLVED overload's sig, which is stored on
// the CallExpr's `resolvedOverloadIdx`. handleHover walks the AST to find
// the enclosing CallExpr and substitutes the winning overload's type.
//
// Position coordinates are 0-indexed LSP — the phase5Overloads.ms source
// uses tabs so `area` starts at column 11 (tab + "const s = " = 11 chars).

// line 1: `const n = g(1);` — g at 10, inside the call at 12; line 3: `const h: F = ...` — F at 9
const OPTIONAL_PARAMS = "function g(a: int32, xs?: string[]): int32 { return xs != null ? xs.length : a; }\nconst n = g(1);\ntype F = (x?: int32) => int32;\nconst h: F = (x?: int32): int32 => 0;\n";

function optionalQuery(method: string, line: int32, character: int32): string {
	const db = testDb("file:///optional.ms", OPTIONAL_PARAMS);
	const params = `{"textDocument":{"uri":"file:///optional.ms"},"position":{"line":${line},"character":${character}}}`;
	return method == "hover" ? handleHover("80", lspJsonOf(params), db) : handleSignatureHelp("81", lspJsonOf(params), db);
}

test "hover writes an optional parameter as optional, not as nullable" {
	const r = optionalQuery("hover", 1, 10);
	assert r.indexOf("xs?: string[]") >= 0;
	assert r.indexOf("| null") < 0;
}

test "signature help writes an optional parameter as optional" {
	assert optionalQuery("signatureHelp", 1, 12).indexOf("xs?: string[]") >= 0;
}

test "hover on a function type alias writes its optional parameter as optional" {
	const r = optionalQuery("hover", 3, 9);
	assert r.indexOf("x?: int32") >= 0;
	assert r.indexOf("| null") < 0;
}

const CLASS_VARS = "class Box { n: int32 = 1; }\nfunction makeBox(): Box { return new Box(); }\nconst b = makeBox();\nconst c = new Box();\nconst o = { n: 1 };\n";

function classVarHover(line: int32, character: int32): string {
	const db = testDb("file:///classVars.ms", CLASS_VARS);
	return handleHover("82", lspJsonOf(`{"textDocument":{"uri":"file:///classVars.ms"},"position":{"line":${line},"character":${character}}}`), db);
}

test "hover on a class instance names the class, from a call and from new alike" {
	assert classVarHover(2, 6).indexOf("const b: Box") >= 0;
	assert classVarHover(3, 6).indexOf("const c: Box") >= 0;
}

test "hover on an object literal variable still lists its fields" {
	assert classVarHover(4, 6).indexOf("const o: {") >= 0;
}

test "phase 5 hover: Kind.Circle call shows Circle overload" {
	const src = loadExample("src/test/fixtures/lsp/phase5Overloads.ms");
	assert src.length > 0;
	const uri = "file:///ex-phase5hovC.ms";
	const db = testDb(uri, src);
	// Line 26 col 11: `\tconst c = area(Kind.Circle, { radius: 4 });`
	const params = "{\"textDocument\":{\"uri\":\"file:///ex-phase5hovC.ms\"},\"position\":{\"line\":26,\"character\":11}}";
	const r = handleHover("200", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 200;
	assert r.indexOf("Kind.Circle", 0) >= 0;
	assert r.indexOf("radius", 0) >= 0;
}

test "phase 5 hover: Kind.Square call shows Square overload" {
	const src = loadExample("src/test/fixtures/lsp/phase5Overloads.ms");
	assert src.length > 0;
	const uri = "file:///ex-phase5hovS.ms";
	const db = testDb(uri, src);
	// Line 30 col 11: `\tconst s = area(Kind.Square, { side: 5 });`
	const params = "{\"textDocument\":{\"uri\":\"file:///ex-phase5hovS.ms\"},\"position\":{\"line\":30,\"character\":11}}";
	const r = handleHover("201", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 201;
	assert r.indexOf("Kind.Square", 0) >= 0;
	assert r.indexOf("side", 0) >= 0;
	// Negative assertion: must NOT surface the Circle variant any more.
	assert r.indexOf("Kind.Circle", 0) < 0;
}

test "phase 5 hover: Kind.Line call shows Line overload" {
	const src = loadExample("src/test/fixtures/lsp/phase5Overloads.ms");
	assert src.length > 0;
	const uri = "file:///ex-phase5hovL.ms";
	const db = testDb(uri, src);
	// Line 34 col 11: `\tconst l = area(Kind.Line, { length: 10 });`
	const params = "{\"textDocument\":{\"uri\":\"file:///ex-phase5hovL.ms\"},\"position\":{\"line\":34,\"character\":11}}";
	const r = handleHover("202", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 202;
	assert r.indexOf("Kind.Line", 0) >= 0;
	assert r.indexOf("length", 0) >= 0;
}

test "phase 5 hover: runtime kind shows wide impl" {
	// Opposite direction: when overload resolution picks the wide impl
	// (runtime Kind value, not an EnumLiteral), hover must show the wide
	// signature — NOT a specific variant.
	const src = loadExample("src/test/fixtures/lsp/phase5Overloads.ms");
	assert src.length > 0;
	const uri = "file:///ex-phase5hovR.ms";
	const db = testDb(uri, src);
	// Line 40 col 11: `\tconst r = area(runtime, runtimeData);`
	const params = "{\"textDocument\":{\"uri\":\"file:///ex-phase5hovR.ms\"},\"position\":{\"line\":40,\"character\":11}}";
	const r = handleHover("203", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 203;
	// Wide impl: `area(k: Kind, ...)` — Kind without a member-access dot.
	// Must NOT show `Kind.Circle` / `Kind.Square` / `Kind.Line`.
	assert r.indexOf("Kind.Circle", 0) < 0;
	assert r.indexOf("Kind.Square", 0) < 0;
	assert r.indexOf("Kind.Line", 0) < 0;
	// Should mention `k: Kind` (with a param label before it).
	assert r.indexOf("Kind", 0) >= 0;
}

test "phase 5 hover: identifier-as-value falls back to primary" {
	// `const f = area;` — hovering on `area` here has no enclosing CallExpr
	// whose callee is this position. Hover must fall back to the primary
	// (first-declared overload — Circle here), matching goto-def semantics
	// for the declaration target. This is the degenerate case that the
	// CallExpr walk is designed to skip cleanly via returning null.
	const src = "enum K { A, B }\n"
		+ "function g(k: K.A): number;\n"
		+ "function g(k: K.B): number;\n"
		+ "function g(k: K): number { return 0; }\n"
		+ "const f = g;\n";
	const uri = "file:///ex-ovlvalue.ms";
	const db = testDb(uri, src);
	// Line 4 col 10: position of `g` in `const f = g;` (0-indexed: tab=0, c=0 nope — no tab here).
	// `const f = g;` — c=0 o=1 n=2 s=3 t=4 space=5 f=6 space=7 ==8 space=9 g=10.
	const params = "{\"textDocument\":{\"uri\":\"file:///ex-ovlvalue.ms\"},\"position\":{\"line\":4,\"character\":10}}";
	const r = handleHover("204", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 204;
	// Falls back to the primary sig (K.A, declared first).
	assert r.indexOf("K.A", 0) >= 0;
}

test "type hint for untyped var" {
	const db = testDb("file:///test.ms", "const x = 42;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":10,\"character\":0}}}";
	const r = handleInlayHint("40", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 40;
	assert r.length > 50;
}

test "empty for unknown doc" {
	const db = createTransAmDb();
	const params = "{\"textDocument\":{\"uri\":\"file:///nope.ms\"},\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":10,\"character\":0}}}";
	const r = handleInlayHint("41", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 41;
}

test "dispatch inlay hint" {
	const db = testDb("file:///test.ms", "const y = true;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":10,\"character\":0}}}";
	const r = lspDispatch("textDocument/inlayHint", "42", lspJsonOf(params), db, testCache());
	assert lspJsonOf(r).id.asInt32(-1) == 42;
}

test "array size hint: inferred type shows string[4]" {
	const db = testDb("file:///test.ms", "const a = new Array<string>(4);");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":10,\"character\":0}}}";
	const r = handleInlayHint("43", lspJsonOf(params), db);
	assert r.indexOf("string[4]") >= 0;
}

test "array size hint: annotated type shows string[8] trailing" {
	const db = testDb("file:///test.ms", "const e: string[] = new Array(8);");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":10,\"character\":0}}}";
	const r = handleInlayHint("44", lspJsonOf(params), db);
	assert r.indexOf("string[8]") >= 0;
}

test "no array size hint for empty new Array<T>()" {
	const db = testDb("file:///test.ms", "const a = new Array<string>();");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":10,\"character\":0}}}";
	const r = handleInlayHint("45", lspJsonOf(params), db);
	assert r.indexOf("string[]") >= 0;
}

// Padding rules: Type hints have NO paddingLeft (label `: T` follows the
// identifier whose source already ends with a separator). Exception hints DO
// have paddingLeft (separate `throws E` from preceding `try` keyword or name).
// Parameter hints have paddingRight (separate `name:` from following arg).
test "type hint has no paddingLeft, no paddingRight" {
	const db = testDb("file:///test.ms", "const x = 42;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":10,\"character\":0}}}";
	const r = handleInlayHint("46", lspJsonOf(params), db);
	// JSON should contain `"paddingLeft":false` and `"paddingRight":false`
	assert r.indexOf("\"paddingLeft\":false") >= 0;
	assert r.indexOf("\"paddingRight\":false") >= 0;
}

test "parameter hint has paddingRight, no paddingLeft" {
	const db = testDb("file:///test.ms", "function foo(name: number): void {}\nfoo(42);");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":10,\"character\":0}}}";
	const r = handleInlayHint("47", lspJsonOf(params), db);
	// At least one hint with kind=2 (Parameter) should have paddingRight=true
	assert r.indexOf("\"label\":\"name:\"") >= 0;
	assert r.indexOf("\"paddingRight\":true") >= 0;
}

test "exception hint has paddingLeft" {
	const db = testDb("file:///test.ms", "function f(s: string) { return Result.ok(1) as Result<number, string>; }");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":10,\"character\":0}}}";
	const r = handleInlayHint("48", lspJsonOf(params), db);
	// Exception hint label starts with "throws " — verify it's present and padded
	assert r.indexOf("\"label\":\"throws ") >= 0;
	assert r.indexOf("\"paddingLeft\":true") >= 0;
}

test "try-expr in var-decl produces no duplicate hints (real pipeline)" {
	// Real-pipeline regression guard for VSCode duplicate-hint reports.
	// Source mirrors std/fs/index.cms readLines shape.
	const src = "import { Result } from \"std/core/system\";\n"
		+ "interface IoError { msg: string; }\n"
		+ "function readFile(p: string): Result<string, IoError> { return Result.ok(\"\"); }\n"
		+ "export function readLines(path: string): Result<string[], IoError> {\n"
		+ "\tconst content = try readFile(path);\n"
		+ "\treturn Result.ok([]);\n"
		+ "}";
	const db = testDb("file:///test.ms", src);
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"range\":{\"start\":{\"line\":0,\"character\":0},\"end\":{\"line\":20,\"character\":0}}}";
	const r = handleInlayHint("60", lspJsonOf(params), db);
	let stringHintCount = 0;
	let throwsHintCount = 0;
	let i = 0;
	while (i < r.length) {
		const idx = r.indexOf("\"label\":\": string\"", i);
		if (idx < 0) break;
		stringHintCount = stringHintCount + 1;
		i = idx + 1;
	}
	i = 0;
	while (i < r.length) {
		const idx = r.indexOf("\"label\":\"throws IoError\"", i);
		if (idx < 0) break;
		throwsHintCount = throwsHintCount + 1;
		i = idx + 1;
	}
	assert stringHintCount == 1;
	assert throwsHintCount == 1;
}

test "finds all references to a variable" {
	const db = testDb("file:///test.ms", "const abc = 1;\nconst def = abc + 2;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":0,\"character\":6},\"context\":{\"includeDeclaration\":true}}";
	const r = handleReferences("50", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 50;
	assert lspJsonItems(lspJsonOf(r).result).length == 2;
}

test "unknown doc returns empty refs" {
	const db = createTransAmDb();
	const params = "{\"textDocument\":{\"uri\":\"file:///nope.ms\"},\"position\":{\"line\":0,\"character\":0},\"context\":{\"includeDeclaration\":true}}";
	const r = handleReferences("51", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 51;
	assert stringify(lspJsonOf(r).result) == "[]";
}

test "dispatch routes refs" {
	const db = testDb("file:///test.ms", "const x = 1;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":0,\"character\":6},\"context\":{\"includeDeclaration\":true}}";
	const r = lspDispatch("textDocument/references", "52", lspJsonOf(params), db, testCache());
	assert lspJsonOf(r).id.asInt32(-1) == 52;
	assert lspJsonItems(lspJsonOf(r).result).length == 1;
}

test "renames variable occurrences" {
	const db = testDb("file:///test.ms", "const abc = 1;\nconst def = abc + 2;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":0,\"character\":6},\"newName\":\"xyz\"}";
	const r = handleRename("60", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 60;
	assert r.length > 60;
}

test "unknown doc returns null rename" {
	const db = createTransAmDb();
	const params = "{\"textDocument\":{\"uri\":\"file:///nope.ms\"},\"position\":{\"line\":0,\"character\":0},\"newName\":\"xyz\"}";
	const r = handleRename("61", lspJsonOf(params), db);
	assert lspJsonOf(r).id.asInt32(-1) == 61;
}

test "empty newName returns null" {
	const db = testDb("file:///test.ms", "const x = 1;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":0,\"character\":6},\"newName\":\"\"}";
	const r = lspJsonOf(handleRename("62", lspJsonOf(params), db));
	assert r.id.asInt32(-1) == 62;
	assert r.kind == JsonKind.Object && r.keys.indexOf("result") >= 0 && r.result.kind == JsonKind.Null, stringify(r);
}

test "missing newName answers InvalidParams" {
	const db = testDb("file:///test.ms", "const x = 1;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":0,\"character\":6}}";
	const r = lspJsonOf(handleRename("65", lspJsonOf(params), db));
	assert r.id.asInt32(-1) == 65;
	assert r.error.code.asInt32(0) == -32602, stringify(r);
}

test "dispatch routes rename" {
	const db = testDb("file:///test.ms", "const x = 1;");
	const params = "{\"textDocument\":{\"uri\":\"file:///test.ms\"},\"position\":{\"line\":0,\"character\":6},\"newName\":\"y\"}";
	const r = lspDispatch("textDocument/rename", "63", lspJsonOf(params), db, testCache());
	assert lspJsonOf(r).id.asInt32(-1) == 63;
}

test "Trans-Am cache hit on comment-only change" {
	const db = createTransAmDb();
	const path = "/test.ms";
	dbSetFileText(db, path, "const x = 1;");
	const ctx1 = dbTypeCheck(db, path);
	assert ctx1 != null;
	assert db.revision.value == 1;
	dbSetFileText(db, path, "const x = 1; // comment");
	assert db.revision.value == 2;
	const ctx2 = dbTypeCheck(db, path);
	assert ctx2 != null;
}

// ===== Phase 5 Integration Tests =====

function didOpenParams(uri: string, text: string): string {
	return `{"textDocument":{"uri":${lspJsonString(uri)},"languageId":"metascript","version":1,"text":${lspJsonString(text)}}}`;
}

function didChangeParams(uri: string, text: string): string {
	return `{"textDocument":{"uri":${lspJsonString(uri)},"version":2},"contentChanges":[{"text":${lspJsonString(text)}}]}`;
}

// core.ms holds `const Scope` typed only by its initializer and exports no macro, so the db binds it
// without checking it; probe.ms's macro reads the type of the name it is given through getType.
const MACRO_CONST_DIR = "src/test/fixtures/lsp/macroForeignConst";

function macroConstDiagnostics(main: string): string {
	const uri = `file://${cwd()}/${MACRO_CONST_DIR}/main.ms`;
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(didOpenParams(uri, main)), db);
	return buildDiagnosticsJson(uri, db, lspUriToPath(uri));
}

test "a macro reads the inferred type of a module const the db only binds, in a generic instance" {
	const diags = macroConstDiagnostics("import { view } from \"./lib\";\nconsole.log(view<string>(\"x\"));\n");
	assert diags.indexOf("has no inferred type") < 0, diags;
}

test "a macro reads the inferred type of a module const the db only binds, called from the open file" {
	const diags = macroConstDiagnostics("import { scopeType } from \"./probe\";\nimport { Scope } from \"./core\";\nconsole.log(scopeType(\"Scope\"));\n");
	assert diags.indexOf("has no inferred type") < 0, diags;
}

test "didChange publishes diagnostics post-drain" {
	const uri = "file:///test.ms";
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(didOpenParams(uri, "const x = 1;")), db);
	handleDidChange(lspJsonOf(didChangeParams(uri, "const x = 1;\nconst y = 2;")), db);
	const diag = publishPendingDiagnostics(db);
	assert diag.indexOf("publishDiagnostics") >= 0;
	assert diag.indexOf(uri) >= 0;
}

function testDiagnosticItems(json: string, uri: string): JsonValue[] {
	const parsed = parseJson(json);
	if (!parsed.ok) throw new Error(parsed.error);
	const message = parsed.value;
	if (message.getDynamicField("jsonrpc").asString() != "2.0"
		|| message.getDynamicField("method").asString() != "textDocument/publishDiagnostics") {
		throw new Error("Expected publishDiagnostics: " + json);
	}
	const params = message.getDynamicField("params");
	if (params.getDynamicField("uri").asString() != uri) throw new Error("Wrong diagnostics URI: " + json);
	const diagnostics = params.getDynamicField("diagnostics");
	if (diagnostics.kind != JsonKind.Array) throw new Error("Expected diagnostics array: " + json);
	return diagnostics.items;
}

function testPublishedItems(wire: string, uri: string): JsonValue[] {
	let remaining = wire;
	let found = false;
	let items: JsonValue[] = [];
	while (remaining.byteLength > 0) {
		const headerEnd = remaining.indexOf("\r\n\r\n");
		if (headerEnd < 0) throw new Error("Missing diagnostics frame header");
		const size = lspParseContentLength(remaining.byteSlice(0, headerEnd));
		const bodyStart = headerEnd + 4;
		if (size < 0 || bodyStart + size > remaining.byteLength) throw new Error("Invalid diagnostics frame length");
		const json = remaining.byteSlice(bodyStart, bodyStart + size);
		if (lspJsonOf(json).params.uri.asString() == uri) {
			if (found) throw new Error("Duplicate diagnostics notification: " + uri);
			items = testDiagnosticItems(json, uri);
			found = true;
		}
		remaining = remaining.byteSlice(bodyStart + size, remaining.byteLength);
	}
	if (!found) throw new Error("Missing diagnostics notification: " + uri);
	return items;
}

test "didChange with error then fix clears diagnostics" {
	const uri = "file:///lsp-clear.ms";
	const db = createTransAmDb();
	const before = testDiagnosticItems(handleDidOpen(lspJsonOf(didOpenParams(uri, "export const value: int32 = \"wrong\";")), db), uri);
	assert before.length == 1;
	assert before[0].getDynamicField("message").asString() == "Type 'string' is not assignable to type 'int32'";
	assert before[0].getDynamicField("severity").asInt32(-1) == 1;
	assert before[0].getDynamicField("source").asString() == "metascript";
	handleDidChange(lspJsonOf(didChangeParams(uri, "export const value: int32 = 42;")), db);
	assert testPublishedItems(publishPendingDiagnostics(db), uri).length == 0;
	assert publishPendingDiagnostics(db) == "";
}

test "didChange publishes a new error after clearing the previous one" {
	const uri = "file:///lsp-clear-again.ms";
	const db = createTransAmDb();
	assert testDiagnosticItems(handleDidOpen(lspJsonOf(didOpenParams(uri, "export const value: int32 = true;")), db), uri).length == 1;
	handleDidChange(lspJsonOf(didChangeParams(uri, "export const value: int32 = 42;")), db);
	assert testPublishedItems(publishPendingDiagnostics(db), uri).length == 0;
	handleDidChange(lspJsonOf(didChangeParams(uri, "export const value: int32 = \"wrong\";")), db);
	const after = testPublishedItems(publishPendingDiagnostics(db), uri);
	assert after.length == 1;
	assert after[0].getDynamicField("message").asString() == "Type 'string' is not assignable to type 'int32'";
}

test "multi-file: edit B updates A diagnostics" {
	const db = createTransAmDb();
	const depUri = "file:///lsp-import/b.ms";
	const uri = "file:///lsp-import/a.ms";
	const good = "export function foo(): int32 { return 1; }";
	handleDidOpen(lspJsonOf(didOpenParams(depUri, good)), db);
	assert testDiagnosticItems(handleDidOpen(lspJsonOf(didOpenParams(uri, "import { foo } from \"./b\";\nexport const x: int32 = foo();")), db), uri).length == 0;
	handleDidChange(lspJsonOf(didChangeParams(depUri, "export function foo(): string { return \"wrong\"; }")), db);
	const after = testPublishedItems(publishPendingDiagnostics(db), uri);
	assert after.length == 1;
	assert after[0].getDynamicField("message").asString() == "Type 'string' is not assignable to type 'int32'";
	assert after[0].getDynamicField("severity").asInt32(-1) == 1;
	handleDidChange(lspJsonOf(didChangeParams(depUri, good)), db);
	assert testPublishedItems(publishPendingDiagnostics(db), uri).length == 0;
}

test "cancelled type check is not cached and retry checks the same text" {
	const db = createTransAmDb();
	const path = "/lsp-cancel.ms";
	const uri = "file:///lsp-cancel.ms";
	dbSetFileText(db, path, "export const value: int32 = \"wrong\";");
	requestCancel(db.cancelCtx);
	dbTypeCheck(db, path);
	assert !dbCheckIsCurrent(db, path);
	assert db.depStack.frames.length == 0;
	assert !db.checkInProgress.has(path);
	resetCancel(db.cancelCtx);
	const diagnostics = testDiagnosticItems(lspNotification("textDocument/publishDiagnostics", buildDiagnosticsJson(uri, db, path)), uri);
	assert diagnostics.length == 1;
	assert diagnostics[0].getDynamicField("message").asString() == "Type 'string' is not assignable to type 'int32'";
	assert dbCheckIsCurrent(db, path);
}

function stopAtProbe(db: TransAmDb, probe: int32): int32[] {
	const probes: int32[] = [0];
	db.cancelCtx.inputPending = () => {
		probes[0] += 1;
		return probes[0] == probe;
	};
	return probes;
}

const STOP_SOURCE = "const a = 1;\nconst b = a;\nexport const value: int32 = \"wrong\";";
const STOP_HOVER = "{\"textDocument\":{\"uri\":\"file:///lsp-stop.ms\"},\"position\":{\"line\":2,\"character\":14}}";

test "a check stopped for input at a top-level statement is not cached and the re-run matches an uninterrupted check" {
	const uri = "file:///lsp-stop.ms";
	const path = "/lsp-stop.ms";
	const fresh = createTransAmDb();
	dbSetFileText(fresh, path, STOP_SOURCE);
	const wanted = buildDiagnosticsJson(uri, fresh, path);
	const wantedHover = handleHover("1", lspJsonOf(STOP_HOVER), fresh);
	const db = createTransAmDb();
	dbSetFileText(db, path, STOP_SOURCE);
	const probes = stopAtProbe(db, 3);
	dbTypeCheck(db, path);
	assert probes[0] == 3;
	assert db.cancelCtx.stoppedForInput;
	assert !dbCheckIsCurrent(db, path);
	assert db.depStack.frames.length == 0;
	assert !db.checkInProgress.has(path);
	resetCancel(db.cancelCtx);
	db.cancelCtx.inputPending = null;
	assert buildDiagnosticsJson(uri, db, path) == wanted;
	assert handleHover("1", lspJsonOf(STOP_HOVER), db) == wantedHover;
	assert dbCheckIsCurrent(db, path);
}

test "a check stopped for input leaves the module context of the last finished check registered" {
	const path = "/lsp-stop-ctx.ms";
	const db = createTransAmDb();
	dbSetFileText(db, path, STOP_SOURCE);
	dbTypeCheck(db, path);
	const finished = lookupModuleCtx(db.dispatchRegistry.instantiation, path);
	assert finished != null;
	dbSetFileText(db, path, STOP_SOURCE + "\nexport const more = 1;");
	stopAtProbe(db, 2);
	dbTypeCheck(db, path);
	assert db.cancelCtx.stoppedForInput;
	assert lookupModuleCtx(db.dispatchRegistry.instantiation, path) == finished;
}

test "a check stopped for input registers no module context for a module never checked before" {
	const path = "/lsp-stop-first.ms";
	const db = createTransAmDb();
	dbSetFileText(db, path, STOP_SOURCE);
	stopAtProbe(db, 2);
	dbTypeCheck(db, path);
	assert db.cancelCtx.stoppedForInput;
	assert lookupModuleCtx(db.dispatchRegistry.instantiation, path) == null;
}

test "diagnostics stopped for input stay pending and publish the same once input is read" {
	const uri = "file:///lsp-stop-pending.ms";
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(didOpenParams(uri, "export const value: int32 = 1;")), db);
	handleDidChange(lspJsonOf(didChangeParams(uri, STOP_SOURCE)), db);
	stopAtProbe(db, 2);
	assert publishPendingDiagnostics(db) == "";
	assert db.cancelCtx.stoppedForInput;
	resetCancel(db.cancelCtx);
	db.cancelCtx.inputPending = null;
	const items = testPublishedItems(publishPendingDiagnostics(db), uri);
	assert items.length == 1;
	assert items[0].getDynamicField("message").asString() == "Type 'string' is not assignable to type 'int32'";
	assert publishPendingDiagnostics(db) == "";
}

test "position-only edits preserve UTF-16 diagnostic spans through undo" {
	const db = createTransAmDb();
	const uri = "file:///lsp-position.ms";
	const source = "export const value: int32 = \"wrong\";";
	assert testDiagnosticItems(handleDidOpen(lspJsonOf(didOpenParams(uri, source)), db), uri).length == 1;
	const prefixes = [
		"\n", "\r\n\r\n", "\n// moved\n", "", "/*a*/ ", "/*é*/ ",
		"/*😀*/ ", "\n/*é*/ ", "\r\n\r\n/*😀*/ ", "",
	];
	const lines = [1, 2, 2, 0, 0, 0, 0, 1, 2, 0];
	const characters = [28, 28, 28, 28, 34, 34, 35, 34, 35, 28];
	for (let i = 0; i < prefixes.length; i += 1) {
		const text = prefixes[i] + source;
		handleDidChange(lspJsonOf(didChangeParams(uri, text)), db);
		const warm = testPublishedItems(publishPendingDiagnostics(db), uri);
		assert warm.length == 1;
		const cold = testDiagnosticItems(handleDidOpen(lspJsonOf(didOpenParams(uri, text)), createTransAmDb()), uri);
		assert cold.length == 1;
		for (const diagnostic of [warm[0], cold[0]]) {
			assert diagnostic.getDynamicField("message").asString()
				== "Type 'string' is not assignable to type 'int32'";
			assert diagnostic.getDynamicField("severity").asInt32(-1) == 1;
			assert diagnostic.getDynamicField("source").asString() == "metascript";
			const range = diagnostic.getDynamicField("range");
			const start = range.getDynamicField("start");
			const end = range.getDynamicField("end");
			assert start.getDynamicField("line").asInt32(-1) == lines[i];
			assert start.getDynamicField("character").asInt32(-1) == characters[i];
			assert end.getDynamicField("line").asInt32(-1) == lines[i];
			assert end.getDynamicField("character").asInt32(-1) == characters[i] + 1;
		}
	}
}

function utf16Span(item: JsonValue): string {
	const range = item.range;
	const start = range.start;
	const end = range.end;
	if (start.line.asInt32(-1) != end.line.asInt32(-1)) return "multiline:" + stringify(range);
	return (start.line.asInt32(-1) as int32) + ":" + (start.character.asInt32(-1) as int32)
		+ "-" + (end.character.asInt32(-1) as int32);
}

function utf16SpansMatch(label: string, items: JsonValue[], expected: string[]): boolean {
	const spans: string[] = [];
	for (const item of items) spans.push(utf16Span(item));
	let matched = spans.length == expected.length;
	for (const span of expected) {
		if (spans.indexOf(span) < 0) matched = false;
	}
	if (!matched) writeStderr(label + ": expected " + expected.join(",") + " got " + spans.join(",") + "\n");
	return matched;
}

test "queries read and answer UTF-16 positions after non-ASCII text" {
	const prefixes = ["", "/*é*/ ", "/*😀*/ ", "/*é*/\n/*😀*/ ", "/*é*/\r\n/*😀*/ ", ""];
	const gaps = ["", "", "", "", "", "/*é😀*/ "];
	const lines = [0, 0, 0, 1, 1, 0];
	const declarations = [6, 12, 13, 13, 13, 6];
	const uses = [23, 29, 30, 30, 30, 31];
	const uri = "file:///query-utf16.ms";
	for (let i = 0; i < prefixes.length; i++) {
		const db = testDb(uri, prefixes[i] + "const s = 1; " + gaps[i] + "const t = s;");
		const decl = lines[i] + ":" + declarations[i] + "-" + (declarations[i] + 1);
		const use = lines[i] + ":" + uses[i] + "-" + (uses[i] + 1);
		const params = "{\"textDocument\":{\"uri\":" + lspJsonString(uri) + "},\"position\":{\"line\":"
			+ lines[i] + ",\"character\":" + uses[i] + "}";
		const label = "utf16 case " + i;
		assert utf16SpansMatch(label + " definition", lspJsonItems(lspJsonOf(handleDefinition("80", lspJsonOf(params + "}"), db)).result), [decl]);
		assert utf16SpansMatch(label + " hover", [lspJsonOf(handleHover("81", lspJsonOf(params + "}"), db)).result], [use]);
		assert utf16SpansMatch(label + " references", lspJsonItems(lspJsonOf(handleReferences("82", lspJsonOf(params + ",\"context\":{\"includeDeclaration\":true}}"), db)).result), [decl, use]);
		assert utf16SpansMatch(label + " highlight", lspJsonItems(lspJsonOf(handleDocumentHighlight("83", lspJsonOf(params + "}"), db)).result), [decl, use]);
		const rename = handleRename("84", lspJsonOf(params + ",\"newName\":\"v\"}"), db);
		const edits = lspJsonItems(lspJsonOf(rename).result.changes.getDynamicField(uri));
		assert utf16SpansMatch(label + " rename", edits, [decl, use]);
		for (const edit of edits) assert edit.newText.asString() == "v";
	}
}

test "semantic UTF-16 deltas survive prefix and gap edits and undo" {
	const initialized = parseJson(handleInitialize("71"));
	assert initialized.ok;
	if (initialized.ok) {
		const legend = initialized.value.getDynamicField("result")
			.getDynamicField("capabilities").getDynamicField("semanticTokensProvider")
			.getDynamicField("legend");
		const types = legend.getDynamicField("tokenTypes");
		const modifiers = legend.getDynamicField("tokenModifiers");
		if (types.kind != JsonKind.Array) throw new Error("Expected semantic token types");
		if (modifiers.kind != JsonKind.Array) throw new Error("Expected semantic token modifiers");
		assert types.items.length > 8;
		assert modifiers.items.length > 2;
		assert types.items[8].asString() == "variable";
		assert modifiers.items[0].asString() == "declaration";
		assert modifiers.items[2].asString() == "readonly";
	}
	const db = createTransAmDb();
	const path = "/semantic-token-utf16.ms";
	const uri = "file:///semantic-token-utf16.ms";
	const params = "{\"textDocument\":{\"uri\":" + lspJsonString(uri) + "}}";
	const prefixes = [
		"", "/*a*/ ", "/*é*/ ", "/*😀*/ ", "\n/*é*/ ", "\r\n\r\n/*😀*/ ", "", "", "",
	];
	const gaps = ["", "", "", "", "", "", "/*é*/ ", "/*😀*/ ", ""];
	const lines = [0, 0, 0, 0, 1, 2, 0, 0, 0];
	const characters = [6, 12, 12, 13, 12, 13, 6, 6, 6];
	const deltas = [17, 17, 17, 17, 17, 17, 23, 24, 17];
	for (let i = 0; i < prefixes.length; i++) {
		const source = prefixes[i] + "const first = 1; " + gaps[i] + "const second = first;";
		assert dbSetFileText(db, path, source);
		const response = handleSemanticTokensFull("71", lspJsonOf(params), db);
		assert dbTypeCheck(db, path).errors.length == 0;
		const parsed = parseJson(response);
		assert parsed.ok;
		if (parsed.ok) {
			assert parsed.value.getDynamicField("jsonrpc").asString() == "2.0";
			assert parsed.value.getDynamicField("id").asInt32(-1) == 71;
			const data = parsed.value.getDynamicField("result").getDynamicField("data");
			if (data.kind != JsonKind.Array) throw new Error("Expected semantic token data");
			const expected = [
				lines[i], characters[i], 5, 8, 5,
				0, deltas[i], 6, 8, 5,
				0, 9, 5, 8, 4,
			];
			assert data.items.length == expected.length;
			for (let j = 0; j < expected.length; j++) {
				assert data.items[j].asInt32(-1) == expected[j];
			}
		}
		assert handleSemanticTokensFull("71", lspJsonOf(params), db) == response;
		const revision = db.revision.value;
		assert !dbSetFileText(db, path, source);
		assert db.revision.value == revision;
		assert handleSemanticTokensFull("71", lspJsonOf(params), db) == response;
	}
}

const RECHECK_SOURCE = "import { Result } from \"std/core/system\";\n"
	+ "import { bump } from \"./dep\";\n"
	+ "function foo(x: number): number { return bump(x) + 1; }\nconst y = foo(42);";

function recheckDb(dir: string): TransAmDb {
	const db = testDb(`file://${dir}/test.ms`, RECHECK_SOURCE);
	dbSetFileText(db, `${dir}/dep.ms`, "export function bump(x: number): number { return x + 1; }");
	const user = getFileId(db.fileInput, `${dir}/test.ms`);
	recordModuleImport(db.moduleDeps, user, getFileId(db.fileInput, `${dir}/dep.ms`));
	return db;
}

function bindWork(db: TransAmDb): string {
	return `bound=${db.cache.bound} collected=${db.cache.collected}`;
}

function recomputedSince(db: TransAmDb, revision: int32): string[] {
	const keys: string[] = [];
	for (const entry of db.cache.entries) {
		if (entry.computedAt < revision) continue;
		const path = getFilePath(db.fileInput, entry.key.fileId);
		keys.push(`${entry.key.queryKind.toString()} ${path}`);
	}
	return keys;
}

function recomputeCount(db: TransAmDb): int32 {
	let total = 0;
	for (const count of db.cache.recomputed) total += count;
	return total;
}

function checkedType(db: TransAmDb, path: string, name: string): string {
	const ctx = dbTypeCheck(db, path);
	if (ctx.errors.length > 0) return `${ctx.errors.length} errors`;
	const sym = lookupLocal(ctx.table, name);
	return sym != null ? typeDisplayName(sym.symbolType) : "";
}

test "a fresh check computes each query of the file and its import once" {
	const db = recheckDb("/fresh");
	assert checkedType(db, "/fresh/test.ms", "y") == "number";
	const recomputed = recomputedSince(db, 0).join(",");
	const expected = "Preprocess /fresh/test.ms,Parse /fresh/test.ms,Preprocess /fresh/dep.ms,Parse /fresh/dep.ms"
		+ ",TypeCheck /fresh/test.ms,Impl /fresh/test.ms";
	assert recomputed == expected, recomputed;
	assert recomputeCount(db) == 6;
	assert bindWork(db) == "bound=1 collected=1", bindWork(db);
}

test "re-checking a body edit recomputes only the edited file's parse, check and implementation digest" {
	const path = "/body/test.ms";
	const db = recheckDb("/body");
	assert checkedType(db, path, "y") == "number";
	const entries = db.cache.entries.length;
	const bound = db.cache.bound;
	const collected = db.cache.collected;
	assert dbSetFileText(db, path, RECHECK_SOURCE.replace("bump(x) + 1", "bump(x) + 2"));
	const revision = db.revision.value;
	const before = recomputeCount(db);
	assert checkedType(db, path, "y") == "number";
	const recomputed = recomputedSince(db, revision);
	const expected = `Preprocess ${path},Parse ${path},TypeCheck ${path},Impl ${path}`;
	assert recomputed.join(",") == expected, recomputed.join(",");
	assert recomputeCount(db) - before == 4;
	assert db.cache.entries.length == entries;
	assert db.cache.bound - bound == 1 && db.cache.collected - collected == 0, bindWork(db);
	const hits = db.cache.hits;
	const ctx = dbTypeCheck(db, path);
	assert dbTypeCheck(db, path) == ctx;
	assert db.cache.hits - hits == 2;
	assert recomputeCount(db) - before == 4;
	assert db.cache.bound - bound == 1 && db.cache.collected - collected == 0, bindWork(db);
}

function wideSource(imports: int32, first: string): string {
	let head = "";
	let body = `let y: number = ${first};\n`;
	for (let i = 0; i < imports; i += 1) {
		head += `import { bump${i} } from "./dep${i}";\n`;
		body += `y = y + bump${i}(1);\n`;
	}
	return head + body;
}

function wideDb(dir: string, imports: int32): TransAmDb {
	const db = createTransAmDb();
	const path = `${dir}/test.ms`;
	dbSetFileText(db, path, wideSource(imports, "0"));
	const user = getFileId(db.fileInput, path);
	for (let i = 0; i < imports; i += 1) {
		dbSetFileText(db, `${dir}/dep${i}.ms`, `export function bump${i}(x: number): number { return x + ${i}; }`);
		recordModuleImport(db.moduleDeps, user, getFileId(db.fileInput, `${dir}/dep${i}.ms`));
	}
	return db;
}

test "a body edit of a file with 300 imports binds and recomputes that file alone" {
	const path = "/wide/test.ms";
	const db = wideDb("/wide", 300);
	assert checkedType(db, path, "y") == "number";
	const bound = db.cache.bound;
	const before = recomputeCount(db);
	assert dbSetFileText(db, path, wideSource(300, "1"));
	assert checkedType(db, path, "y") == "number";
	assert db.cache.bound - bound == 1, bindWork(db);
	assert recomputeCount(db) - before == 4, `${recomputeCount(db) - before}`;
}

test "a comment edit of one of 300 imports binds that import and its importer" {
	const path = "/wideLeaf/test.ms";
	const db = wideDb("/wideLeaf", 300);
	assert checkedType(db, path, "y") == "number";
	const bound = db.cache.bound;
	assert dbSetFileText(db, "/wideLeaf/dep7.ms", "// head\nexport function bump7(x: number): number { return x + 7; }");
	assert checkedType(db, path, "y") == "number";
	assert db.cache.bound - bound <= 2, bindWork(db);
}

// util.ms is checked by another db, as the prelude db checks a build.ms global import;
// mid.ms imports it, and an edit elsewhere must leave mid.ms and its importer verified.
function heldImportDb(): TransAmDb {
	const util = "export function ut(x: number): number { return x; }";
	const other = createTransAmDb();
	dbSetFileText(other, "/held/util.ms", util);
	dbTypeCheck(other, "/held/util.ms");
	const db = testDb("file:///held/main.ms", "const z = 1;");
	dbSetFileText(db, "/held/util.ms", util);
	dbSetFileText(db, "/held/mid.ms", "import { ut } from \"./util\";\nexport const y = ut(1);");
	dbSetFileText(db, "/held/top.ms", "import { y } from \"./mid\";\nconst w = y;");
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, "/held/mid.ms"), getFileId(db.fileInput, "/held/util.ms"));
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, "/held/top.ms"), getFileId(db.fileInput, "/held/mid.ms"));
	return db;
}

test "an edit elsewhere leaves verified a module whose import another db checked" {
	const db = heldImportDb();
	assert checkedType(db, "/held/mid.ms", "y") == "number";
	assert dbSetFileText(db, "/held/main.ms", "const z = 2;");
	const before = recomputeCount(db);
	assert dbCheckIsCurrent(db, "/held/mid.ms");
	assert recomputeCount(db) == before;
}

test "an edit elsewhere leaves verified the importer of a module whose import another db checked" {
	const db = heldImportDb();
	assert checkedType(db, "/held/mid.ms", "y") == "number";
	assert checkedType(db, "/held/top.ms", "w") == "number";
	assert dbSetFileText(db, "/held/main.ms", "const z = 2;");
	assert dbCheckIsCurrent(db, "/held/top.ms");
}

// mid.ms imports dep.ms, which this db only binds, and dep.ms imports leaf.ms.
function boundImportDb(root: string): TransAmDb {
	const db = testDb(`file://${root}/main.ms`, "const z = 1;");
	dbSetFileText(db, `${root}/leaf.ms`, "export function base(x: number): number { return x; }");
	dbSetFileText(db, `${root}/dep.ms`, "import { base } from \"./leaf\";\nexport function bump(x: number) { return base(x); }");
	dbSetFileText(db, `${root}/mid.ms`, "import { bump } from \"./dep\";\nexport const y = bump(1);");
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, `${root}/mid.ms`), getFileId(db.fileInput, `${root}/dep.ms`));
	return db;
}

test "an edit elsewhere leaves verified a module whose import this db only binds" {
	const root = "/boundElsewhere";
	const db = boundImportDb(root);
	assert checkedType(db, `${root}/mid.ms`, "y") == "number";
	assert dbSetFileText(db, `${root}/main.ms`, "const z = 2;");
	const before = recomputeCount(db);
	assert dbCheckIsCurrent(db, `${root}/mid.ms`);
	assert recomputeCount(db) == before;
}

test "an edit below a bound import re-checks the module that reads it" {
	const root = "/boundBelow";
	const db = boundImportDb(root);
	assert checkedType(db, `${root}/mid.ms`, "y") == "number";
	assert dbSetFileText(db, `${root}/leaf.ms`, "export function base(x: number): string { return \"s\"; }");
	assert !dbCheckIsCurrent(db, `${root}/mid.ms`);
	assert checkedType(db, `${root}/mid.ms`, "y") == "string", checkedType(db, `${root}/mid.ms`, "y");
}

test "re-checking after an edit two imports down rebinds the unchanged import between" {
	const path = "/chain/test.ms";
	const db = testDb(`file://${path}`, "import { bump } from \"./dep\";\nconst y = bump(1);");
	dbSetFileText(db, "/chain/dep.ms", "import { base } from \"./leaf\";\nexport function bump(x: number) { return base(x); }");
	dbSetFileText(db, "/chain/leaf.ms", "export function base(x: number): number { return x; }");
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, path), getFileId(db.fileInput, "/chain/dep.ms"));
	assert checkedType(db, path, "y") == "number";
	assert dbSetFileText(db, path, "import { bump } from \"./dep\";\nconst y = bump(2);");
	assert checkedType(db, path, "y") == "number";
	assert dbSetFileText(db, "/chain/leaf.ms", "export function base(x: number): string { return \"s\"; }");
	assert checkedType(db, path, "y") == "string", checkedType(db, path, "y");
}

test "re-checking an importer after a dependency body edit reuses the importer's parse" {
	const dep = "/recheck/dep.ms";
	const user = "/recheck/user.ms";
	const db = createTransAmDb();
	dbSetFileText(db, dep, "export function one(): int32 { return 1; }");
	dbSetFileText(db, user, "import { one } from \"./dep\";\nexport const n = one();");
	recordModuleImport(db.moduleDeps, getFileId(db.fileInput, user), getFileId(db.fileInput, dep));
	dbParse(db, dep);
	assert checkedType(db, user, "n") == "int32";
	assert bindWork(db) == "bound=1 collected=1", bindWork(db);
	assert dbSetFileText(db, dep, "export function one(): int32 { return 2; }");
	const revision = db.revision.value;
	const before = recomputeCount(db);
	dbParse(db, dep);
	assert checkedType(db, user, "n") == "int32";
	const recomputed = recomputedSince(db, revision);
	const expected = `Preprocess ${dep},Parse ${dep},TypeCheck ${user},Impl ${user}`;
	assert recomputed.join(",") == expected, recomputed.join(",");
	assert recomputeCount(db) - before == 4;
	const parseKey = createQueryKey(TaQueryKind.Parse, getFileId(db.fileInput, user));
	const userParse = cacheGet(db.cache, parseKey);
	assert userParse.computedAt < revision && userParse.verifiedAt == db.revision.value;
	assert bindWork(db) == "bound=2 collected=2", bindWork(db);
}

const DEP_WITH_PCT = "export struct Dice { seed: int32; }\nexport function pct(this dice: Dice, k: int32): int32 { return dice.seed + k; }\n";
const DEP_WITH_PERCENT = "export struct Dice { seed: int32; }\nexport function percent(this dice: Dice, k: int32): int32 { return dice.seed + k; }\n";
const USE_PERCENT = "import { Dice } from \"./dep\";\nexport function rollOnce(dice: Dice): int32 { return dice.percent(1); }\n";

const syncRunTag = String(Math.floor(Math.random() * 1000000000));

function syncTmpDir(name: string): string {
	const tmp = env.get("TMPDIR") != "" ? env.get("TMPDIR") : "/tmp";
	const dir = normalize(tmp + "/msc-lspsync-" + name + "-" + syncRunTag);
	mkdir(dir);
	return physicalPath(dir);
}

function syncOpenParams(path: string, text: string): string {
	return "{\"textDocument\":{\"uri\":" + lspJsonString(lspPathToUri(path))
		+ ",\"languageId\":\"metascript\",\"version\":1,\"text\":" + lspJsonString(text) + "}}";
}

function syncDocumentParams(path: string): string {
	return "{\"textDocument\":{\"uri\":" + lspJsonString(lspPathToUri(path)) + "}}";
}

function syncWatchedParams(path: string, changeType: int32): string {
	return "{\"changes\":[{\"uri\":" + lspJsonString(lspPathToUri(path)) + ",\"type\":" + changeType + "}]}";
}

function syncMemberParams(path: string): string {
	const col = USE_PERCENT.split("\n")[1].indexOf("dice.percent") + 5;
	const document = syncDocumentParams(path);
	return document.byteSlice(0, document.byteLength - 1) +
		`,"position":{"line":1,"character":${col}}}`;
}

function syncReportsMissingPercent(db: TransAmDb, path: string): boolean {
	return buildDiagnosticsJson(lspPathToUri(path), db, path).indexOf("'percent'") >= 0;
}

function syncReportsAnything(db: TransAmDb, path: string): boolean {
	return buildDiagnosticsJson(lspPathToUri(path), db, path).indexOf("\"message\"") >= 0;
}

test "a dependency changed on disk re-checks an open importer" {
	const dir = syncTmpDir("changed");
	const depPath = dir + "/dep.ms";
	const usePath = dir + "/use.ms";
	writeFile(depPath, DEP_WITH_PCT);
	writeFile(usePath, USE_PERCENT);
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(syncOpenParams(usePath, USE_PERCENT)), db);
	assert syncReportsMissingPercent(db, usePath);
	const cache = createCompletionCache();
	const params = syncMemberParams(usePath);
	handleCompletion("1", lspJsonOf(params), db, cache);
	const before = handleCompletion("2", lspJsonOf(params), db, cache);
	assert cache.snapshot != null;
	assert before.includes("\"label\":\"pct\"");
	writeFile(depPath, DEP_WITH_PERCENT);
	handleDidChangeWatchedFiles(lspJsonOf(syncWatchedParams(depPath, 2)), db);
	publishPendingDiagnostics(db);
	assert !syncReportsMissingPercent(db, usePath);
	const after = handleCompletion("3", lspJsonOf(params), db, cache);
	assert after.includes("\"label\":\"percent\"");
	assert !after.includes("\"label\":\"pct\"");
	markDocumentClosed(usePath);
}

test "an importer published on open is not republished while its diagnostics stay the same" {
	const dir = syncTmpDir("opened");
	const depPath = dir + "/dep.ms";
	const usePath = dir + "/use.ms";
	writeFile(depPath, DEP_WITH_PERCENT);
	writeFile(usePath, USE_PERCENT);
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(syncOpenParams(depPath, DEP_WITH_PERCENT)), db);
	handleDidOpen(lspJsonOf(syncOpenParams(usePath, USE_PERCENT)), db);
	assert !syncReportsMissingPercent(db, usePath);
	assert buildTransitiveDiagnosticsWire(db, depPath) == "";
	markDocumentClosed(depPath);
	markDocumentClosed(usePath);
}

function dependentsPublishedAfterDepEdit(db: TransAmDb, depPath: string): string {
	handleDidChange(lspJsonOf(syncDocumentParams(depPath).byteSlice(0, syncDocumentParams(depPath).byteLength - 1) + ",\"contentChanges\":[{\"text\":" + lspJsonString(DEP_WITH_PCT) + "}]}"), db);
	return buildTransitiveDiagnosticsWire(db, depPath);
}

test "editing a dependency publishes nothing for an importer that was closed" {
	const dir = syncTmpDir("closedImporter");
	const depPath = dir + "/dep.ms";
	const usePath = dir + "/use.ms";
	writeFile(depPath, DEP_WITH_PERCENT);
	writeFile(usePath, USE_PERCENT);
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(syncOpenParams(depPath, DEP_WITH_PERCENT)), db);
	handleDidOpen(lspJsonOf(syncOpenParams(usePath, USE_PERCENT)), db);
	handleDidClose(lspJsonOf(syncDocumentParams(usePath)), db);
	const wire = dependentsPublishedAfterDepEdit(db, depPath);
	markDocumentClosed(depPath);
	assert wire == "", wire;
}

test "editing a dependency publishes nothing for an importer that was only checked, never opened" {
	const dir = syncTmpDir("checkedImporter");
	const depPath = dir + "/dep.ms";
	const usePath = dir + "/use.ms";
	writeFile(depPath, DEP_WITH_PERCENT);
	writeFile(usePath, USE_PERCENT);
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(syncOpenParams(depPath, DEP_WITH_PERCENT)), db);
	lspEnsureFileLoaded(db, usePath);
	assert dbTypeCheck(db, usePath) != null;
	const wire = dependentsPublishedAfterDepEdit(db, depPath);
	markDocumentClosed(depPath);
	assert wire == "", wire;
}

test "a created module re-checks only the checks that probed its path, open or not" {
	const dir = syncTmpDir("createdProbe");
	const other = dir + "/other.ms";
	const use = dir + "/use.ms";
	const closed = dir + "/closed.ms";
	const importsLater = 'import { later } from "./later";\nexport const v: int32 = later;\n';
	writeFile(other, "export const o: int32 = 1;\n");
	writeFile(use, importsLater);
	writeFile(closed, importsLater);
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(syncOpenParams(other, "export const o: int32 = 1;\n")), db);
	handleDidOpen(lspJsonOf(syncOpenParams(use, importsLater)), db);
	lspEnsureFileLoaded(db, closed);
	dbTypeCheck(db, closed);
	const before = dbCheckIsCurrent(db, other) && dbCheckIsCurrent(db, use) && dbCheckIsCurrent(db, closed);
	writeFile(dir + "/later.ms", "export const later: int32 = 2;\n");
	handleDidChangeWatchedFiles(lspJsonOf(syncWatchedParams(dir + "/later.ms", 1)), db);
	const otherKept = dbCheckIsCurrent(db, other);
	const useStale = !dbCheckIsCurrent(db, use);
	const closedStale = !dbCheckIsCurrent(db, closed);
	markDocumentClosed(other);
	markDocumentClosed(use);
	assert before;
	assert otherKept;
	assert useStale;
	assert closedStale;
	assert dbTypeCheck(db, closed).errors.length == 0;
}

test "an open document ignores disk events for itself" {
	const dir = syncTmpDir("open");
	const depPath = dir + "/dep.ms";
	writeFile(depPath, DEP_WITH_PCT);
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(syncOpenParams(depPath, DEP_WITH_PERCENT)), db);
	handleDidChangeWatchedFiles(lspJsonOf(syncWatchedParams(depPath, 2)), db);
	assert dbGetSource(db, depPath) == DEP_WITH_PERCENT;
	markDocumentClosed(depPath);
}

test "closing a document falls back to disk and re-checks its importers" {
	const dir = syncTmpDir("closed");
	const depPath = dir + "/dep.ms";
	const usePath = dir + "/use.ms";
	writeFile(depPath, DEP_WITH_PCT);
	writeFile(usePath, USE_PERCENT);
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(syncOpenParams(depPath, DEP_WITH_PERCENT)), db);
	handleDidOpen(lspJsonOf(syncOpenParams(usePath, USE_PERCENT)), db);
	assert !syncReportsMissingPercent(db, usePath);
	const cache = createCompletionCache();
	const params = syncMemberParams(usePath);
	handleCompletion("1", lspJsonOf(params), db, cache);
	const before = handleCompletion("2", lspJsonOf(params), db, cache);
	assert cache.snapshot != null;
	assert before.includes("\"label\":\"percent\"");
	handleDidClose(lspJsonOf(syncDocumentParams(depPath)), db);
	assert dbGetSource(db, depPath) == DEP_WITH_PCT;
	assert publishPendingDiagnostics(db).indexOf("'percent'") >= 0;
	assert syncReportsMissingPercent(db, usePath);
	const after = handleCompletion("3", lspJsonOf(params), db, cache);
	assert after.includes("\"label\":\"pct\"");
	assert !after.includes("\"label\":\"percent\"");
	markDocumentClosed(usePath);
}

test "a deleted dependency is absent and its importer reports it" {
	const dir = syncTmpDir("deleted");
	const depPath = dir + "/dep.ms";
	const usePath = dir + "/use.ms";
	writeFile(depPath, DEP_WITH_PERCENT);
	writeFile(usePath, USE_PERCENT);
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(syncOpenParams(usePath, USE_PERCENT)), db);
	assert !syncReportsAnything(db, usePath);
	remove(depPath);
	handleDidChangeWatchedFiles(lspJsonOf(syncWatchedParams(depPath, 3)), db);
	publishPendingDiagnostics(db);
	assert dbGetSource(db, depPath) == "";
	assert syncReportsAnything(db, usePath);
	markDocumentClosed(usePath);
}

const PREFERS_A = 'import { v } from "./a";\nconst s: string = v;\n';

function deletedPreferredModuleFallsBack(name: string, preferred: string): string {
	const dir = syncTmpDir(name);
	const preferredPath = dir + "/a.ms";
	const fallbackPath = dir + "/a/index.ms";
	const usePath = dir + "/use.ms";
	writeFile(preferredPath, preferred);
	mkdir(dir + "/a");
	writeFile(fallbackPath, 'export const v: string = "fallback";\n');
	writeFile(usePath, PREFERS_A);
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(syncOpenParams(usePath, PREFERS_A)), db);
	const reportedBefore = syncReportsAnything(db, usePath);
	remove(preferredPath);
	handleDidChangeWatchedFiles(lspJsonOf(syncWatchedParams(preferredPath, 3)), db);
	const deleted = publishPendingDiagnostics(db);
	const afterDelete = dbResolveImport(db, usePath, "./a");
	const reportedAfterDelete = syncReportsAnything(db, usePath);
	writeFile(preferredPath, preferred);
	handleDidChangeWatchedFiles(lspJsonOf(syncWatchedParams(preferredPath, 1)), db);
	publishPendingDiagnostics(db);
	const afterCreate = dbResolveImport(db, usePath, "./a");
	const reportedAfterCreate = syncReportsAnything(db, usePath);
	markDocumentClosed(usePath);
	if (!reportedBefore) return "no diagnostic before the delete";
	if (deleted.indexOf(lspJsonString(lspPathToUri(usePath))) < 0) return "the importer is not republished on the delete: " + deleted;
	if (afterDelete != fallbackPath) return "after the delete ./a resolves to " + afterDelete;
	if (reportedAfterDelete) return "after the delete: " + buildDiagnosticsJson(lspPathToUri(usePath), db, usePath);
	if (afterCreate != preferredPath) return "after the create ./a resolves to " + afterCreate;
	return reportedAfterCreate ? "" : "no diagnostic after the create";
}

test "a deleted module an import prefers gives the import to its next candidate, and created again takes it back" {
	const failure = deletedPreferredModuleFallsBack("deletedPreferred", "export const v: int32 = 1;\n");
	assert failure == "", failure;
}

test "a deleted empty module an import prefers gives the import to its next candidate, and created again takes it back" {
	const failure = deletedPreferredModuleFallsBack("deletedEmptyPreferred", "");
	assert failure == "", failure;
}

test "a document opened through a linked directory is the module an import of it resolves to" {
	if (platform == "windows") return;
	const real = syncTmpDir("linkedOpen");
	const linked = real + "-link";
	remove(linked);
	assert symlink(real, linked).ok;
	writeFile(real + "/dep.ms", DEP_WITH_PCT);
	writeFile(real + "/use.ms", USE_PERCENT);
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(syncOpenParams(linked + "/dep.ms", DEP_WITH_PERCENT)), db);
	const resolved = dbResolveImport(db, real + "/use.ms", "./dep");
	const source = dbGetSource(db, resolved);
	markDocumentClosed(real + "/dep.ms");
	remove(linked);
	assert resolved == real + "/dep.ms", resolved;
	assert source == DEP_WITH_PERCENT, source;
}

test "a document opened through a linked directory is republished under its own URI when its dependency changes or is deleted" {
	if (platform == "windows") return;
	const real = syncTmpDir("linked");
	const linked = real + "-link";
	remove(linked);
	assert symlink(real, linked).ok;
	const depPath = linked + "/dep.ms";
	const usePath = linked + "/use.ms";
	writeFile(depPath, DEP_WITH_PCT);
	writeFile(usePath, USE_PERCENT);
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(syncOpenParams(usePath, USE_PERCENT)), db);
	writeFile(depPath, DEP_WITH_PERCENT);
	handleDidChangeWatchedFiles(lspJsonOf(syncWatchedParams(depPath, 2)), db);
	const changed = publishPendingDiagnostics(db);
	remove(depPath);
	handleDidChangeWatchedFiles(lspJsonOf(syncWatchedParams(depPath, 3)), db);
	const deleted = publishPendingDiagnostics(db);
	markDocumentClosed(real + "/use.ms");
	remove(linked);
	const useUri = lspJsonString(lspPathToUri(usePath));
	assert changed.indexOf(useUri) >= 0 && changed.indexOf("'percent'") < 0, changed;
	assert deleted.indexOf(useUri) >= 0 && deleted.indexOf("\"message\"") >= 0, deleted;
}

test "a created file resolves an open importer's missing import" {
	const dir = syncTmpDir("created");
	const depPath = dir + "/dep.ms";
	const usePath = dir + "/use.ms";
	remove(depPath);
	writeFile(usePath, USE_PERCENT);
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(syncOpenParams(usePath, USE_PERCENT)), db);
	assert syncReportsAnything(db, usePath);
	writeFile(depPath, DEP_WITH_PERCENT);
	handleDidChangeWatchedFiles(lspJsonOf(syncWatchedParams(depPath, 1)), db);
	publishPendingDiagnostics(db);
	assert !syncReportsAnything(db, usePath);
	markDocumentClosed(usePath);
}

test "a created file resolves a closed importer when it is reopened" {
	const dir = syncTmpDir("reopened");
	const depPath = dir + "/dep.ms";
	const usePath = dir + "/use.ms";
	remove(depPath);
	writeFile(usePath, USE_PERCENT);
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(syncOpenParams(usePath, USE_PERCENT)), db);
	assert syncReportsAnything(db, usePath);
	handleDidClose(lspJsonOf(syncDocumentParams(usePath)), db);
	writeFile(depPath, DEP_WITH_PERCENT);
	handleDidChangeWatchedFiles(lspJsonOf(syncWatchedParams(depPath, 1)), db);
	publishPendingDiagnostics(db);
	handleDidOpen(lspJsonOf(syncOpenParams(usePath, USE_PERCENT)), db);
	assert !syncReportsAnything(db, usePath);
	markDocumentClosed(usePath);
}

test "watched files are registered only for clients that support it" {
	const supported = decodeInitializeParams(lspJsonOf("{\"capabilities\":{\"workspace\":{\"didChangeWatchedFiles\":{\"dynamicRegistration\":true}}}}"));
	assert supported.ok && clientSupportsWatchedFileRegistration(supported.value);
	const unsupported = decodeInitializeParams(lspJsonOf("{\"capabilities\":{\"workspace\":{}}}"));
	assert unsupported.ok && !clientSupportsWatchedFileRegistration(unsupported.value);
	assert !decodeInitializeParams(lspJsonOf("{}")).ok;
	const request = watchedFilesRegistration();
	assert lspJsonOf(request).method.asString() == "client/registerCapability";
	assert request.indexOf("**/*.ms") >= 0;
	assert request.indexOf("workspace/didChangeWatchedFiles") >= 0;
}

function applyRangeFormatting(source: string, line: number, character: number): string {
	const db = testDb("file:///rangefmt.ms", source);
	const pos = `{"line":${line},"character":${character}}`;
	const params = `{"textDocument":{"uri":"file:///rangefmt.ms"},"range":{"start":${pos},"end":${pos}},"options":{"tabSize":2,"insertSpaces":true}}`;
	const r = lspDispatch("textDocument/rangeFormatting", "20", lspJsonOf(params), db, testCache());
	const at = r.indexOf("\"result\":", 0);
	if (at < 0) return "NO RESULT: " + r;
	const items = lspJsonItems(lspJsonOf(r.byteSlice(at + 9, r.byteLength - 1)));
	let out = source;
	let i = items.length - 1;
	while (i >= 0) {
		const range = items[i].range;
		const s = range.start;
		const e = range.end;
		const lines = LineIndex.buildLsp(out);
		const startLine = (s.line.asInt32(-1) as int32) + 1;
		const endLine = (e.line.asInt32(-1) as int32) + 1;
		const from = lines.lineStart(startLine) + lspByteColumnIn(lines, out, startLine, s.character.asInt32(-1) as int32) - 1;
		const to = lines.lineStart(endLine) + lspByteColumnIn(lines, out, endLine, e.character.asInt32(-1) as int32) - 1;
		out = out.byteSlice(0, from) + items[i].newText.asString() + out.byteSlice(to, out.byteLength);
		i = i - 1;
	}
	return out;
}

const RANGE_FMT_SOURCE = "const xs = [\n\t1,\n\t2,\n];\nfunction f(): Node {\n\tlet   x=1;\n\treturn <panel title=\"a fairly long title value\" subtitle=\"another long value\" onClose={handleClose}>body</panel>;\n}\n";

test "rangeFormatting is advertised" {
	assert handleInitialize("1").indexOf("\"documentRangeFormattingProvider\":true") >= 0;
}

test "rangeFormatting rewrites only the statement under the range" {
	assert applyRangeFormatting(RANGE_FMT_SOURCE, 5, 3) == "const xs = [\n\t1,\n\t2,\n];\nfunction f(): Node {\n\tlet x = 1;\n\treturn <panel title=\"a fairly long title value\" subtitle=\"another long value\" onClose={handleClose}>body</panel>;\n}\n";
}

test "rangeFormatting breaks a long JSX statement under its own tab indentation" {
	assert applyRangeFormatting(RANGE_FMT_SOURCE, 6, 3) == "const xs = [\n\t1,\n\t2,\n];\nfunction f(): Node {\n\tlet   x=1;\n\treturn <panel\n\t\ttitle=\"a fairly long title value\"\n\t\tsubtitle=\"another long value\"\n\t\tonClose={handleClose}\n\t>body</panel>;\n}\n";
}

test "rangeFormatting on an already formatted statement returns no edit" {
	assert applyRangeFormatting("const a = 1;\n", 0, 2) == "const a = 1;\n";
}

test "onTypeFormatting is advertised with its trigger characters" {
	assert handleInitialize("1").indexOf("\"documentOnTypeFormattingProvider\":{\"firstTriggerCharacter\":\";\",\"moreTriggerCharacter\":[\"}\"]}") >= 0;
}

test "onTypeFormatting is dispatched and formats the statement a semicolon ends" {
	const source = "function f(): int32 {\n\tlet   x=1;\n\treturn x;\n}\n";
	const db = testDb("file:///ontype.ms", source);
	const params = "{\"textDocument\":{\"uri\":\"file:///ontype.ms\"},\"position\":{\"line\":1,\"character\":11},\"ch\":\";\",\"options\":{\"tabSize\":2,\"insertSpaces\":true}}";
	const r = lspDispatch("textDocument/onTypeFormatting", "21", lspJsonOf(params), db, testCache());
	assert r.indexOf("\"result\":[{\"range\":{\"start\":{\"line\":1,") >= 0;
}
