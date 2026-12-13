// LSP Handlers — Shared state, caches, and helpers used across handler modules.
//
// Contains CompletionCache, deferred diagnostics publishing, cursor extraction,
// source text access, and import resolution.

import {
	TransAmDb,
	dbSetFileText,
	dbSetFileAbsent,
	dbTypeCheck,
	getFileText,
	getFileId,
} from "../../transam/index";
import { CheckerContext, isCancelled } from "../../../checker/context";
import { SgSuggest } from "../../../checker/suggest";
import { getCancelVersion } from "../../transam/cancel";
import { readFile } from "std/fs";
import { writeStderr } from "std/io";
import {
	lspDecodeParams,
	lspErrorResponse,
	lspUriToPath,
	lspPathToUri,
	INVALID_PARAMS,
} from "../protocol";
import { JsonValue } from "std/serialize/json/types";
import { lspSourcePosition, LspPosition } from "../position";
import { Symbol } from "../../../ast/node";

// ===== Completion Cache =====
// Shared with server.ms via LspServerState.

export class CompletionSnapshot {
	db: TransAmDb;
	revision: int32;
	cancelVersion: int32;
	check: CheckerContext;
}

export class CompletionCache {
	snapshot: CompletionSnapshot | null;
	uri: string; // file URI of last completion
	line: number; // line of last completion (1-indexed, internal)
	anchor: number; // 0-based byte column where the typed prefix starts
	kind: number; // SgCompletionKind of last completion
	prefix: string; // prefix used for last completion
	items: string[]; // cached per-item JSON strings
	scopeCandidates: SgSuggest[];
}

export function completionSnapshotOf(
	db: TransAmDb,
	check: CheckerContext,
): CompletionSnapshot {
	return {
		db,
		revision: db.revision.value,
		cancelVersion: getCancelVersion(db.cancelCtx),
		check,
	};
}

export function completionSnapshotCurrent(
	snapshot: CompletionSnapshot | null,
	db: TransAmDb,
	path: string,
): boolean {
	if (
		snapshot == null ||
		snapshot.db != db ||
		snapshot.revision != db.revision.value
	) {
		return false;
	}
	const cancelVersion = getCancelVersion(db.cancelCtx);
	const check = dbTypeCheck(db, path);
	return (
		check == snapshot.check &&
		snapshot.revision == db.revision.value &&
		!isCancelled(db.cancelCtx, cancelVersion)
	);
}

export function clearCompletionCache(cache: CompletionCache): void {
	cache.snapshot = null;
	cache.uri = "";
	cache.line = -1;
	cache.anchor = -1;
	cache.kind = -1;
	cache.prefix = "";
	cache.items = [];
	cache.scopeCandidates = [];
}

export function fillCompletionCache(
	cache: CompletionCache,
	snapshot: CompletionSnapshot,
	pos: LspCursorParams,
	kind: int32,
	prefix: string,
	items: string[],
	scopeCandidates: SgSuggest[] = [],
): void {
	if (
		isCancelled(snapshot.db.cancelCtx, snapshot.cancelVersion) ||
		snapshot.db.revision.value != snapshot.revision
	) {
		clearCompletionCache(cache);
		return;
	}
	cache.snapshot = snapshot;
	cache.scopeCandidates = scopeCandidates;
	storeCompletion(cache, pos, kind, prefix, items);
}

export function createCompletionCache(): CompletionCache {
	return {
		snapshot: null,
		uri: "",
		line: -1,
		anchor: -1,
		kind: -1,
		prefix: "",
		items: [],
		scopeCandidates: [],
	};
}

export function storeCompletion(
	cache: CompletionCache,
	pos: LspCursorParams,
	kind: int32,
	prefix: string,
	items: string[],
): void {
	cache.uri = pos.uri;
	cache.line = pos.line;
	cache.anchor = pos.col - prefix.length;
	cache.kind = kind;
	cache.prefix = prefix;
	cache.items = items;
}

export function completionCacheServes(
	cache: CompletionCache,
	pos: LspCursorParams,
	kind: int32,
	prefix: string,
): boolean {
	return (
		cache.uri == pos.uri &&
		cache.line == pos.line &&
		cache.kind == kind &&
		cache.anchor == pos.col - prefix.length &&
		prefix.length >= cache.prefix.length &&
		prefix.startsWith(cache.prefix)
	);
}

// Deferred diagnostics: didChange marks files as changed. Post-drain publishes diagnostics.
export struct ChangedFile {
	path: string;
	uri: string;
}

let _changedFiles: ChangedFile[] = [];
let _changedPaths: HashSet<string> = new HashSet<string>();

export function markFileChanged(path: string, uri: string): void {
	if (_changedPaths.has(path)) {
		return;
	}
	_changedPaths.add(path);
	_changedFiles.push({ path, uri });
}

export function forgetChangedFile(path: string): void {
	if (!_changedPaths.delete(path)) {
		return;
	}
	const kept: ChangedFile[] = [];
	for (const changed of _changedFiles) {
		if (changed.path != path) {
			kept.push(changed);
		}
	}
	_changedFiles = kept;
}

export function drainChangedFiles(): ChangedFile[] {
	const drained = _changedFiles;
	_changedFiles = [];
	_changedPaths = new HashSet<string>();
	return drained;
}

// ===== Shared Helpers =====

// The built-in doc table describes std and prelude declarations; a user declaration spelled
// like one of them (`log`, `parse`) has no built-in doc.
export function lspHasBuiltinDoc(db: TransAmDb, sym: Symbol | null): boolean {
	if (sym == null) {
		return false;
	}
	const modulePath = sym.modulePath != null ? sym.modulePath : "";
	if (
		modulePath.startsWith("std/") ||
		(db.stdPath.length > 0 && modulePath.startsWith(db.stdPath))
	) {
		return true;
	}
	return db.preludeCtx != null && db.preludeCtx.preludeExports.has(sym);
}

export interface LspCursorParams {
	uri: string;
	line: int32; // 1-based (parser convention)
	col: int32; // 0-based (for text offset scanning)
	col1: int32; // 1-based (for AST node position matching)
}

export interface LspTextDocumentIdentifier {
	uri: string;
}

export interface LspTextDocumentParams {
	textDocument: LspTextDocumentIdentifier;
}

export interface LspTextDocumentPositionParams {
	textDocument: LspTextDocumentIdentifier;
	position: LspPosition;
}

export interface LspRange {
	start: LspPosition;
	end: LspPosition;
}

export interface LspRangeParams {
	textDocument: LspTextDocumentIdentifier;
	range: LspRange;
}

// A request whose params do not decode answers InvalidParams; a notification has no answer,
// so its problem goes to the log.
export function lspInvalidParams(id: string, method: string, problem: string): string {
	if (id == "") {
		writeStderr(`[LSP] ${method}: invalid params: ${problem}\n`);
		return "";
	}
	return lspErrorResponse(id, INVALID_PARAMS, `InvalidParams: ${method}: ${problem}`);
}

// LSP's uinteger runs from 0 to 2^31 - 1; the int32 decode bounds the top.
export function lspCheckPosition(p: LspPosition, path: string): Result<LspPosition, string> {
	if (p.line < 0) return Result.err(`field '${path}.line': expected uinteger, got ${p.line}`);
	if (p.character < 0) return Result.err(`field '${path}.character': expected uinteger, got ${p.character}`);
	return Result.ok(p);
}

export function lspDocumentParams(params: JsonValue): Result<LspTextDocumentParams, string> {
	return lspDecodeParams<LspTextDocumentParams>(params);
}

export function lspRangeParams(params: JsonValue): Result<LspRangeParams, string> {
	const decoded = try lspDecodeParams<LspRangeParams>(params);
	try lspCheckPosition(decoded.range.start, "range.start");
	try lspCheckPosition(decoded.range.end, "range.end");
	return Result.ok(decoded);
}

export function lspCursorAt(db: TransAmDb, uri: string, position: LspPosition): Result<LspCursorParams, string> {
	const checked = try lspCheckPosition(position, "position");
	const at = lspSourcePosition(
		dbGetSource(db, lspUriToPath(uri)),
		checked.line + 1,
		checked.character,
	);
	return Result.ok({ uri, line: at.line, col: at.column - 1, col1: at.column });
}

export function lspExtractPosition(params: JsonValue, db: TransAmDb): Result<LspCursorParams, string> {
	const decoded = try lspDecodeParams<LspTextDocumentPositionParams>(params);
	return lspCursorAt(db, decoded.textDocument.uri, decoded.position);
}

// Get raw source text from Trans-Am DB for a given path.
// Used by handlers that need text scanning (completion prefix, callee detection).
export function dbGetSource(db: TransAmDb, path: string): string {
	const fileId = getFileId(db.fileInput, path);
	if (fileId < 0) {
		return "";
	}
	return getFileText(db.fileInput, fileId);
}

// Load a file into the TransAm DB if not already present.
export function lspReadDiskSource(filePath: string): Result<string, string> {
	const readResult = readFile(filePath);
	if (!readResult.ok) {
		return Result.err(filePath);
	}
	return Result.ok(readResult.value);
}

export function lspEnsureFileLoaded(db: TransAmDb, filePath: string): void {
	if (getFileId(db.fileInput, filePath) < 0) {
		const t0 = performance.now();
		const source = lspReadDiskSource(filePath);
		if (source.ok) {
			dbSetFileText(db, filePath, source.value);
		}
		const t1 = performance.now();
		writeStderr("[LSP] loadFile " + filePath + " " + (t1 - t0) + "ms\n");
	}
}

export function lspReloadFromDisk(db: TransAmDb, filePath: string): boolean {
	if (getFileId(db.fileInput, filePath) < 0) {
		return false;
	}
	const source = lspReadDiskSource(filePath);
	return source.ok ? dbSetFileText(db, filePath, source.value) : dbSetFileAbsent(db, filePath);
}

// Insertion order is the order reresolveOpenDocuments publishes in; the set answers membership.
let _openDocuments: string[] = [];
let _openDocumentSet: HashSet<string> = new HashSet<string>();
let _openDocumentUris: HashMap<string, string> = new HashMap<string, string>();

export function markDocumentOpen(path: string, uri: string = ""): void {
	if (uri != "") {
		_openDocumentUris.set(path, uri);
	}
	if (_openDocumentSet.has(path)) {
		return;
	}
	_openDocumentSet.add(path);
	_openDocuments.push(path);
}

export function documentUri(path: string): string {
	return _openDocumentUris.get(path) ?? lspPathToUri(path);
}

export function markDocumentClosed(path: string): void {
	_openDocumentUris.delete(path);
	if (!_openDocumentSet.delete(path)) {
		return;
	}
	const kept: string[] = [];
	for (const open of _openDocuments) {
		if (open != path) {
			kept.push(open);
		}
	}
	_openDocuments = kept;
}

export function isDocumentOpen(path: string): boolean {
	return _openDocumentSet.has(path);
}

export function openDocuments(): string[] {
	const copy: string[] = [];
	for (const open of _openDocuments) {
		copy.push(open);
	}
	return copy;
}

let _staleDependents: string[] = [];

export function markDependentsStale(path: string): void {
	for (const stale of _staleDependents) {
		if (stale == path) {
			return;
		}
	}
	_staleDependents.push(path);
}

export function drainStaleDependents(): string[] {
	const drained = _staleDependents;
	_staleDependents = [];
	return drained;
}
