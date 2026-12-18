// Module Loader — recursive module loading with cycle detection
//
// Loads modules depth-first, building a ModuleGraph with topological loadOrder.
// Uses SourceProvider abstraction for testability (MapProvider for tests,
// FileProvider for real I/O).
//
// Supports backend-aware resolution via ResolverConfig:
//   - Backend-specific extensions (.cms, .jms, .rms, .ems, .wms)
//   - std/ library resolution against configurable stdPath
//   - Multiple search paths for bare imports
//   - Path alias rewriting

import {
	Module, ModuleGraph, ModuleState, createModuleGraph, createModule, createImportEntry, ImportEntry, ParsedModule,
	findModule, hasModule, addModule, pushImportStack, popImportStack, createModuleError, ModuleError, ErrorSeverity,
	evaluationOrder,
} from "./graph";
import {
	resolveImport,
	resolveImportWithConfig,
	isStdImport,
	isMscImport,
	mscSourceRoot,
	ResolverConfig,
	Backend,
	backendName,
	createDefaultConfig,
} from "./resolver";
import { lex } from "../lexer/lexer";
import { Token } from "../lexer/token";
import { definesForBackend } from "../parser/context";
import { createState } from "../parser/cursor";
import { DefineTable, definedValue, createDefineTable, initDefines, defineIdentity } from "../compiler/defines";
import { callStateProgramParser } from "../parser/statements/callbacks";
import "../parser/statements/core";
import { Node, NodeKind, ProgramData, ImportDeclData, ExportDeclData, CallExprData, IdentifierData, StringLiteralData } from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { writeFile, ensureDir, readDir, removeAll, exists } from "std/fs";
import { System, readFile, realpath, cwd, machineSystem } from "../utils/system";
import { IoError } from "std/io/errors";
import { translateHeaderModule, HeaderTranslation, HeaderFacts, completeStructKey } from "./cimport/emit";
import { Diagnostic, DiagSeverity } from "./cparse/error";
import { TargetInfo, targetFor, hostTarget } from "./cparse/target";
import { resolveRuntimeDir, builtinIncludeDir, isBuiltinStubHeader, runtimeRootOfStd } from "../utils/path";
import { isAbsolute, dirname, join, normalize } from "std/fs/path";
import { env, platform } from "std/process";
import { hashContent } from "../utils/contentHash";
import { TIER_EXTENSIONS, TIER_NAMES, raiserRefusal } from "./tiers";
import { flowAddMs, flowsEnabled } from "../compiler/flows";

// ===== Source Provider =====

export interface MapEntry {
	entryPath: string;
	entrySource: string;
}

// Custom read function for Trans-Am integration. When set, bypasses entries/useFileSystem
// and uses the callback (which can record deps in the caller's query frame).
type TaReadFn = (path: string) => Result<string, string>;

export class SourceProvider {
	sources: HashMap<string, string>;  // path → text, the first entry for a path
	stdRoots: HashMap<string, string>; // directory → the nearest ancestor holding a std tree, "" for none
	useFileSystem: boolean;
	taReadFn: TaReadFn;  // null for map/filesystem providers; non-null for Trans-Am-backed
	readLog: string[] | null;   // set per-call by the header-inline cache wrapper to record every probe as "<path>\t<hash>" / "<path>\t-"
	system: System | null;      // what a path is read and canonicalized through: the compile's sandbox, or null for the machine
	headers: HeaderTimings;     // what reading C headers through it cost, the loader half of `--time`
	importRecords: ImportRecords;
	cacheDir: string;           // the compile's local cache, where header modules and import records are kept without a global store; "" keeps none
	toolchainStamp: string;     // the compile's toolchain stamp, which keys its header modules and import records
}

export function createMapProvider(entries: MapEntry[]): SourceProvider {
	const sources = new HashMap<string, string>();
	for (const e of entries) {
		if (!sources.has(e.entryPath)) sources.set(e.entryPath, e.entrySource);
	}
	return { sources, stdRoots: new HashMap<string, string>(), useFileSystem: false, taReadFn: null as unknown as TaReadFn, readLog: null, system: null, headers: new HeaderTimings(), importRecords: new ImportRecords(), cacheDir: "", toolchainStamp: "" };
}

export function createFileSystemProvider(system: System | null = null): SourceProvider {
	return { sources: new HashMap<string, string>(), stdRoots: new HashMap<string, string>(), useFileSystem: true, taReadFn: null as unknown as TaReadFn, readLog: null, system, headers: new HeaderTimings(), importRecords: new ImportRecords(), cacheDir: "", toolchainStamp: "" };
}

// Trans-Am-backed provider. The callback MUST load the file into Trans-Am, record a
// FileText dependency on the current query frame, and return the source read result.
// Constructed by transam/index.ms:createTaSourceProvider.
export function createTaReadProvider(readFn: TaReadFn, system: System | null): SourceProvider {
	return { sources: new HashMap<string, string>(), stdRoots: new HashMap<string, string>(), useFileSystem: false, taReadFn: readFn, readLog: null, system, headers: new HeaderTimings(), importRecords: new ImportRecords(), cacheDir: "", toolchainStamp: "" };
}

export function provideSource(provider: SourceProvider, path: string): Result<string, string> {
	if (provider.taReadFn != null) {
		return provider.taReadFn(path);
	}
	const known = provider.sources.get(path);
	if (known != null) {
		if (provider.readLog != null) provider.readLog.push(`${path}\t${hashContent(known)}`);
		return Result.ok(known);
	}
	if (provider.useFileSystem) {
		const read = readFile(provider.system, path);
		if (read.ok) {
			if (provider.readLog != null) provider.readLog.push(`${path}\t${hashContent(read.value)}`);
			provider.sources.set(path, read.value);
			return Result.ok(read.value);
		}
	}
	if (provider.readLog != null) provider.readLog.push(`${path}\t-`);
	return Result.err(`File not found: ${path}`);
}

// ===== C Header Modules =====
//
// A `.h` path loads as a module whose source is the translation of the declarations its own
// file writes (cimport translateHeaderModule): each C declaration is one declaration however
// many modules and headers reach it.
export class HeaderTimings {
	ms: float64 = 0;
	n: int32 = 0;
	hits: int32 = 0;
}

// ===== Header Disk Cache (build-perf Phase A0) =====
//
// Cache mechanics live in compiler/cache.ms (Layer 5) — loader.ms cannot
// import that module (checker/context → module/graph would make the module
// layer depend on the checker), so the implementations are injected at
// compile.ms module load, the same cycle-breaker pattern as
// parser/statements/callbacks.ms.

type HeaderCacheKeyFn = (source: string, headerPath: string, target: string, stamp: string) => string;
type HeaderCacheLookupFn = (cacheDir: string, stamp: string, key: string) => Result<string, string>;
type HeaderCacheStoreFn = (cacheDir: string, stamp: string, key: string, deps: string[], output: string) => void;

let _hcKeyFn: HeaderCacheKeyFn = null as unknown as HeaderCacheKeyFn;
let _hcLookupFn: HeaderCacheLookupFn = null as unknown as HeaderCacheLookupFn;
let _hcStoreFn: HeaderCacheStoreFn = null as unknown as HeaderCacheStoreFn;

export function registerHeaderCache(keyFn: HeaderCacheKeyFn, lookupFn: HeaderCacheLookupFn, storeFn: HeaderCacheStoreFn): void {
	_hcKeyFn = keyFn;
	_hcLookupFn = lookupFn;
	_hcStoreFn = storeFn;
}

// "" when the disk cache does not apply: cache unregistered, MSC_NO_HEADER_CACHE=1, or a
// provider whose entries may not mirror disk (Trans-Am, map providers).
function headerCacheKey(source: string, headerPath: string, search: string[], provider: SourceProvider, defines: DefineTable): string {
	if (_hcLookupFn == null || provider.cacheDir == "") return "";
	if (provider.taReadFn != null || !provider.useFileSystem) return "";
	if (env.get("MSC_NO_HEADER_CACHE") != "") return "";
	const t = headerTarget(defines);
	return _hcKeyFn(source, headerPath, `${t != null ? `${t.os}-${t.cpu}` : ""}\t${search.join("\t")}`, provider.toolchainStamp);
}

export function headerTarget(defines: DefineTable): TargetInfo {
	const os = definedValue(defines, "os");
	const cpu = definedValue(defines, "cpu");
	return os != "" && cpu != "" ? targetFor(os, cpu) : hostTarget();
}

// The real header goes to the C compiler with its companion `.c`; a builtin stub only stands
// in for a system header while cparse reads, so the C compiler never sees it.
function headerDirectives(path: string, provider: SourceProvider): string {
	if (isBuiltinStubHeader(path)) return "";
	const companion = path.slice(0, path.length - 2) + ".c";
	const compile = provideSource(provider, companion).ok ? `@compile("${companion}");\n` : "";
	return `@include("${path}");\n${compile}`;
}

// A header another header includes is read with the search paths of the header that included it
// as well as its own, as one C translation unit reads every header it includes.
function headerSearchPaths(path: string, root: string, facts: HeaderFacts): string[] {
	const headerDir = dirname(path);
	const search = root != ""
		? [builtinIncludeDir(root), root, headerDir, dirname(headerDir)]
		: [builtinIncludeDir(root), headerDir, dirname(headerDir)];
	for (const p of facts.inheritedSearch.get(path) ?? []) {
		if (!search.includes(p)) search.push(p);
	}
	return search;
}

// The module source of the header at `path` (canonical). `graph`, when given, holds what each
// header's declarations looked like to the first header that read it.
export function headerModuleSource(path: string, defines: DefineTable, root: string, provider: SourceProvider, graph: ModuleGraph | null, facts: HeaderFacts, outErrors: ModuleError[]): string {
	const t0 = performance.now();
	const timings = provider.headers;
	timings.n += 1;
	const raw = provideSource(provider, path);
	if (!raw.ok) {
		outErrors.push(createModuleError(`cannot read C header '${path}'`, 0, 0, ErrorSeverity.Error));
		return "";
	}
	const target = headerTarget(defines);
	if (target == null) {
		outErrors.push(createModuleError(`C header '${path}': no C target model for --os=${definedValue(defines, "os")} --cpu=${definedValue(defines, "cpu")}`, 0, 0, ErrorSeverity.Error));
		return "";
	}
	const search = headerSearchPaths(path, root, facts);
	const key = headerCacheKey(raw.value, path, search, provider, defines);
	const held: Result<string, string> = key != "" ? _hcLookupFn(provider.cacheDir, provider.toolchainStamp, key) : Result.ok("");
	let entry = held.ok ? held.value : "";
	if (entry != "") {
		timings.hits += 1;
	} else {
		const prevLog = provider.readLog;
		const probes: string[] = [];
		if (key != "") provider.readLog = probes;
		const diags: Diagnostic[] = [];
		const reads: string[] = [];
		const completeKeys: string[] = [];
		const translated = translateHeaderModule(raw.value, path, search, diags, reads, target, completeKeys, (spelled: string): string => canonicalModulePath(provider.system, spelled), (included: string): string => {
			const got = readFile(provider.system, included);
			return got.ok ? got.value : "";
		});
		entry = packHeaderEntry(completeKeys, translated, headerDirectives(path, provider) + translated.source);
		provider.readLog = prevLog;
		const refused = diags.find((d: Diagnostic): boolean => d.severity == DiagSeverity.Error);
		if (refused != null && !exists(builtinIncludeDir(root))) {
			outErrors.push(createModuleError(`C header ${refused.file}:${refused.line}:${refused.col}: ${refused.message}; the compiler's own C headers are missing: no directory ${builtinIncludeDir(root)}, which a runtime root carries beside std`, 0, 0, ErrorSeverity.Error));
			return "";
		}
		for (const d of diags) {
			const sev = d.severity == DiagSeverity.Error ? ErrorSeverity.Error : ErrorSeverity.Warning;
			outErrors.push(createModuleError(`C header ${d.file}:${d.line}:${d.col}: ${d.message}`, 0, 0, sev));
		}
		// A run that surfaced diagnostics recomputes next time so they surface again.
		if (key != "" && diags.length == 0) {
			const deps: string[] = [];
			const seen = new HashSet<string>();
			for (const d of probes.concat(reads)) {
				if (!seen.has(d)) { seen.add(d); deps.push(d); }
			}
			_hcStoreFn(provider.cacheDir, provider.toolchainStamp, key, deps, entry);
		}
	}
	const source = unpackHeaderEntry(entry, path, search, graph, facts, outErrors);
	timings.ms += performance.now() - t0;
	return source;
}

// Entry: the complete-struct keys, the own shape hash, one "<file>\t<hash>" line per included
// file, then the module source.
function packHeaderEntry(keys: string[], t: HeaderTranslation, source: string): string {
	let packed = `${keys.length}\n`;
	for (const k of keys) packed = packed + k + "\n";
	packed = packed + hashContent(t.ownShape) + "\n" + `${t.includedShapes.size}\n`;
	for (const [file, shape] of t.includedShapes) packed = packed + `${file}\t${hashContent(shape)}\n`;
	return packed + source;
}

function unpackHeaderEntry(entry: string, path: string, search: string[], graph: ModuleGraph | null, facts: HeaderFacts, outErrors: ModuleError[]): string {
	const lines = entry.split("\n");
	let at = 0;
	const keyCount = lines[at].parseInt();
	at = at + 1;
	for (let i = 0; i < keyCount; i += 1) {
		facts.completeStructs.add(lines[at]);
		at = at + 1;
	}
	if (graph != null) recordHeaderShape(graph, path, lines[at], path, outErrors);
	at = at + 1;
	const shapeCount = lines[at].parseInt();
	at = at + 1;
	const included: string[] = [];
	for (let i = 0; i < shapeCount; i += 1) {
		const tab = lines[at].indexOf("\t");
		included.push(lines[at].slice(0, tab));
		if (graph != null) recordHeaderShape(graph, lines[at].slice(0, tab), lines[at].slice(tab + 1, lines[at].length), path, outErrors);
		at = at + 1;
	}
	facts.includes.set(path, included);
	for (const file of included) {
		if (!facts.inheritedSearch.has(file)) facts.inheritedSearch.set(file, search);
	}
	return lines.slice(at, lines.length).join("\n");
}

// A header whose declarations differ between two readers (a macro an includer defines before
// its #include) would be two different declarations under one name.
function recordHeaderShape(graph: ModuleGraph, file: string, hash: string, reader: string, outErrors: ModuleError[]): void {
	const seen = graph.headerShapes.get(file);
	if (seen == null) {
		graph.headerShapes.set(file, `${hash}\t${reader}`);
		return;
	}
	const tab = seen.indexOf("\t");
	if (seen.slice(0, tab) == hash) return;
	outErrors.push(createModuleError(`C header '${file}' declares something different when read from '${reader}' than from '${seen.slice(tab + 1, seen.length)}': a macro defined before its #include changes it`, 0, 0, ErrorSeverity.Error));
}

export function isCHeaderPath(path: string): boolean {
	if (path.length < 3) return false;
	return path.slice(path.length - 2, path.length) == ".h";
}

// ===== Module Loading =====

function finalizeModule(graph: ModuleGraph, mod: Module, path: string): void {
	popImportStack(graph);
	mod.state = ModuleState.Ready;
	graph.loadOrder.push(path);
}

function loadStart(): float64 {
	return flowsEnabled() ? performance.now() : -1;
}

function loadStop(flow: string, since: float64): void {
	if (since >= 0) flowAddMs(flow, performance.now() - since);
}

export function parseModuleSourceLenient(source: string, defines: DefineTable): Result<ParsedModule, string> {
	return parseModuleLexedLenient(lex(source), defines);
}

// The parse of a module lexed elsewhere, as on a pool task: the lexer reads no defines, so only the parse depends on the build's.
export function parseModuleLexedLenient(lr: Result<Token[], string>, defines: DefineTable): Result<ParsedModule, string> {
	if (!lr.ok) return Result.err(lr.error);
	const state = createState(lr.value, defines);
	const parsed = callStateProgramParser(state);
	if (!parsed.ok) return Result.err(parsed.error);
	return Result.ok({ program: parsed.value, imports: parsedImports(parsed.value, state.sawImportCall), consumedBy: "" });
}

export function parsedImports(program: Node, sawImportCall: boolean): ImportEntry[] {
	const imports: ImportEntry[] = [];
	for (const stmt of (program.data as ProgramData).programStmts) {
		const decl = stmt.kind == NodeKind.ExportDecl ? (stmt.data as ExportDeclData).exportedDecl : stmt;
		if (decl == null || decl.kind != NodeKind.ImportDecl) continue;
		const d = decl.data as ImportDeclData;
		imports.push(createImportEntry(d.importNames, d.importAliases, "", d.importSource));
	}
	if (sawImportCall) {
		for (const specifier of collectImportCalls(program)) imports.push(createImportEntry([], [], "", specifier, true));
	}
	return imports;
}

// ===== Import Records =====
//
// What a module's parse says about its imports (specifier, names, aliases, line, in statement
// order) is a function of its source text and the build's parse defines, so it is kept per module
// in the header store, as the reference keeps one deps file per module. Resolution is not kept: a
// hit replays every import through processImport, which resolves against the disk as it is, so
// the graph, its load order and its cycles come out as a parse would give them. The std prelude
// closure uses records (compile.ms loadPreludeModules), and so does every module a kept session
// loads (loadAndCheckGraph), because its checker holds the parse of each module whose text did not
// change: a hit leaves `program` null, as the deps seed this replaced did, and the checker parses a
// module it needs and holds no tree for.
interface ImportRow {
	specifier: string;
	names: string[];
	aliases: string[];
	line: int32;
}

export class ImportRecords {
	on: boolean = false;
	target: string = "";
	hits: int32 = 0;
	misses: int32 = 0;
	reasons: Map<string, int32> = new Map<string, int32>();
}

export function useImportRecords(provider: SourceProvider, on: boolean, config: ResolverConfig): void {
	const records = provider.importRecords;
	records.on = on;
	if (!on) return;
	records.hits = 0;
	records.misses = 0;
	records.reasons.clear();
	const backend = backendName(config.backend);
	records.target = `${backend}\t${defineIdentity(definesForBackend(config.defines, backend))}`;
}

export function importRecordReport(records: ImportRecords): string {
	let out = `${records.hits}/${records.misses}`;
	for (const reason of records.reasons.keys()) out = `${out} ${reason}x${records.reasons.get(reason)}`;
	return out;
}

function noteImportMiss(records: ImportRecords, reason: string): void {
	records.misses += 1;
	records.reasons.set(reason, (records.reasons.get(reason) ?? 0) + 1);
}

function importRecordKey(source: string, provider: SourceProvider): string {
	if (_hcLookupFn == null || provider.cacheDir == "" || provider.taReadFn != null || !provider.useFileSystem || env.get("MSC_NO_HEADER_CACHE") != "") return "";
	return _hcKeyFn(source, "@imports", provider.importRecords.target, provider.toolchainStamp);
}

function importList(items: string[]): string {
	let out = "";
	for (const item of items) out = `${out}:${item}`;
	return out;
}

function importListOf(text: string): string[] | null {
	if (text == "") return [];
	if (!text.startsWith(":")) return null;
	return text.slice(1, text.length).split(":");
}

function importRowText(rows: ImportRow[]): string {
	const lines: string[] = ["R"];
	for (const r of rows) {
		const fields: string[] = [r.specifier, `${r.line}`, importList(r.names), importList(r.aliases)];
		for (const f of fields) if (f.includes("\t") || f.includes("\n")) return "";
		for (const n of [...r.names, ...r.aliases]) if (n.includes(":")) return "";
		lines.push(fields.join("\t"));
	}
	return lines.join("\n");
}

function importLineOf(text: string): int32 {
	if (text.length == 0 || text.length > 9) return -1;
	let n: int32 = 0;
	for (let i = 0; i < text.length; i += 1) {
		const code = text.byteAt(i);
		if (code < 48 || code > 57) return -1;
		n = n * 10 + (code - 48);
	}
	return n;
}

function importRowsOf(text: string): ImportRow[] | null {
	const lines = text.split("\n");
	if (lines[0] != "R") return null;
	const rows: ImportRow[] = [];
	for (let i = 1; i < lines.length; i += 1) {
		const f = lines[i].split("\t");
		if (f.length != 4) return null;
		const line = importLineOf(f[1]);
		const names = importListOf(f[2]);
		const aliases = importListOf(f[3]);
		if (line < 0 || names == null || aliases == null) return null;
		rows.push({ specifier: f[0], names, aliases, line });
	}
	return rows;
}

function parsedImportRows(program: Node): ImportRow[] {
	const rows: ImportRow[] = [];
	for (const stmt of (program.data as ProgramData).programStmts) {
		const decl = stmt.kind == NodeKind.ExportDecl ? (stmt.data as ExportDeclData).exportedDecl : stmt;
		if (decl == null || decl.kind != NodeKind.ImportDecl) continue;
		const d = decl.data as ImportDeclData;
		rows.push({ specifier: d.importSource, names: d.importNames, aliases: d.importAliases, line: decl.location != null ? decl.location.line : 0 });
	}
	return rows;
}

// Load .ms source module — DRC-isolated (mod stays in this scope)
function loadSourceModule(graph: ModuleGraph, path: string, provider: SourceProvider, config: ResolverConfig, useConfig: int32): boolean {
	const mod = createModule(path);
	mod.state = ModuleState.Loading;
	addModule(graph, mod);
	pushImportStack(graph, path);

	const tSource = loadStart();
	if (isCHeaderPath(path)) {
		const headerErrors: ModuleError[] = [];
		mod.rawSource = headerModuleSource(path, config.defines, runtimeRootOfStd(config.stdPath), provider, graph, graph.dispatchRegistry.headers, headerErrors);
		for (const he of headerErrors) mod.errors.push(he);
		loadStop("load.header", tSource);
	} else {
		const sourceResult = provideSource(provider, path);
		loadStop("load.source", tSource);
		if (!sourceResult.ok) {
			mod.errors.push(createModuleError(sourceResult.error, 0, 0, ErrorSeverity.Error));
			finalizeModule(graph, mod, path);
			return false;
		}
		mod.rawSource = sourceResult.value;
	}
	mod.source = mod.rawSource;

	const tKey = loadStart();
	const records = provider.importRecords;
	const recordKey = records.on && useConfig == 1 && mod.errors.length == 0 ? importRecordKey(mod.source, provider) : "";
	loadStop("load.recordKey", tKey);
	if (recordKey != "") {
		const tRead = loadStart();
		const kept = _hcLookupFn(provider.cacheDir, provider.toolchainStamp, recordKey);
		loadStop("load.recordRead", tRead);
		const rows = kept.ok && kept.value != "" ? importRowsOf(kept.value) : null;
		if (rows != null) {
			records.hits += 1;
			for (const r of rows) processImport(graph, mod, r.specifier, r.names, r.aliases, r.line, false, provider, config, useConfig);
			finalizeModule(graph, mod, path);
			return true;
		}
		noteImportMiss(records, !kept.ok || kept.value != "" ? "corrupt" : "no record");
	} else if (records.on) {
		noteImportMiss(records, "off");
	}

	// Parse with recovery — always get partial AST, errors in state.errors
	const tParse = loadStart();
	const lr = lex(mod.source);
	if (!lr.ok) {
		mod.errors.push(createModuleError(`Lex: ${lr.error}`, 0, 0, ErrorSeverity.Error));
		finalizeModule(graph, mod, path);
		return false;
	}
	const parseState = createState(lr.value, useConfig == 1 ? definesForBackend(config.defines, backendName(config.backend)) : config.defines);
	const parseResult = callStateProgramParser(parseState);
	for (const parseErr of parseState.errors) {
		mod.errors.push(createModuleError(`Parse: ${parseErr}`, 0, 0, ErrorSeverity.Error));
	}
	// NOTE: keep state as Loading until imports are processed — cycle detection
	// in loadModule checks for Loading state to detect circular imports.

	// Walk AST for import declarations (works on partial ASTs)
	if (!parseResult.ok) {
		mod.errors.push(createModuleError(`Parse: ${parseResult.error}`, 0, 0, ErrorSeverity.Error));
		finalizeModule(graph, mod, path);
		return false;
	}
	const program = parseResult.value;
	mod.program = program;
	mod.parsedImports = parsedImports(program, parseState.sawImportCall);
	if (recordKey != "") {
		if (mod.errors.length > 0) noteImportMiss(records, "not stored: parse errors");
		else if (parseState.sawImportCall) noteImportMiss(records, "not stored: dynamic import");
		else {
			const text = importRowText(parsedImportRows(program));
			if (text == "") noteImportMiss(records, "not stored: unrecordable text");
			else _hcStoreFn(provider.cacheDir, provider.toolchainStamp, recordKey, [], text);
		}
	}
	loadStop("load.parse", tParse);
	const pd = program.data as ProgramData;
	for (const stmt of pd.programStmts) {
		if (stmt.kind == NodeKind.ImportDecl) {
			processImportDecl(graph, mod, stmt, provider, config, useConfig);
		} else if (stmt.kind == NodeKind.ExportDecl) {
			// Re-export: export { ... } from "./module" wraps ImportDecl in ExportDecl
			const ed = stmt.data as ExportDeclData;
			if (ed.exportedDecl != null && ed.exportedDecl.kind == NodeKind.ImportDecl) {
				processImportDecl(graph, mod, ed.exportedDecl, provider, config, useConfig);
			}
		}
	}
	if (parseState.sawImportCall) {
		for (const specifier of collectImportCalls(program)) processImport(graph, mod, specifier, [], [], 0, true, provider, config, useConfig);
	}

	// Done loading — mark ready, add to topological order
	finalizeModule(graph, mod, path);
	return true;
}

// Canonicalize a module path: relative paths get joined with cwd so the
// graph keys every file by its absolute path. Without this, a file resolved
// via different code paths (e.g. entry passed as `src/index.ms` vs prelude
// loaded via absolute stdPath) gets two distinct graph entries → two .o
// files emitted with overlapping global symbols → linker duplicate-symbol
// error. Map-provider test paths like `/src/a.ms` already absolute → pass
// through unchanged.
export function canonicalModulePath(system: Readonly<System> | null, path: string): string {
	const spelled = isAbsolute(path) ? normalize(path) : normalize(join(cwd(system), path));
	const physical = realpath(system, spelled);
	return physical != "" ? normalize(physical) : spelled;
}

test "canonicalModulePath — two spellings of one directory share an identity" {
	if (platform == "darwin") assert canonicalModulePath(null, "/tmp") == canonicalModulePath(null, "/private/tmp");
	assert canonicalModulePath(null, "/src/a.ms") == "/src/a.ms";
	assert canonicalModulePath(null, "a/../b/c.ms") == normalize(join(cwd(null), "b/c.ms"));
}

function canonicalizeStdModule(path: string, stdPath: string, provider: SourceProvider): string {
	if (stdPath.length == 0) return path;
	const root = stdRootAbove(dirname(path), provider);
	if (root == "") return path;
	const prefix = join(root, "std") + "/";
	if (path.length > prefix.length && path.slice(0, prefix.length) == prefix) {
		const subpath = path.slice(prefix.length, path.length);
		const candidate = join(stdPath, subpath);
		if (provideSource(provider, candidate).ok) return candidate;
	}
	return path;
}

function stdRootAbove(start: string, provider: SourceProvider): string {
	const known = provider.stdRoots.get(start);
	if (known != null) return known;
	let root = "";
	let dir = start;
	let stepsUp = 0;
	while (dir.length > 1 && stepsUp < 6) {
		if (provideSource(provider, join(dir, "std/core/system/index.ms")).ok) {
			root = dir;
			break;
		}
		const parent = dirname(dir);
		if (parent == dir) break;
		dir = parent;
		stepsUp = stepsUp + 1;
	}
	provider.stdRoots.set(start, root);
	return root;
}

export function moduleIdentity(path: string, config: ResolverConfig, provider: SourceProvider): string {
	return canonicalizeStdModule(canonicalModulePath(provider.system, path), config.stdPath, provider);
}

// useConfig: 0 = bare (skip std, .ms only), 1 = full (use ResolverConfig)
export function loadModule(graph: ModuleGraph, path: string, provider: SourceProvider, config: ResolverConfig, useConfig: int32): Result<boolean, string> {
	const tIdentity = loadStart();
	path = moduleIdentity(path, config, provider);
	loadStop("load.identity", tIdentity);
	// Already in graph — check if still loading (circular import)
	if (hasModule(graph, path)) {
		const existing = findModule(graph, path);
		if (existing != null) {
			if (existing.state == ModuleState.Loading) {
				// Implementation parity: record cycle info
				// Extract cycle path from importStack
				const cycle: string[] = [];
				let inCycle = false;
				for (const sp of graph.importStack) {
					if (sp == path) inCycle = true;
					if (inCycle) cycle.push(sp);
				}
				cycle.push(path); // close the cycle
				const fromPath = graph.importStack.length > 0
					? graph.importStack[graph.importStack.length - 1]
					: path;
				graph.circularDeps.push({ fromPath, toPath: path, cycle, importLine: 0, importNames: [] });
				// Not a hard error — two-phase checking handles circular deps gracefully
			}
		}
		return Result.ok(true);
	}

	// Regular source module
	if (graph.importStack.length == 0) graph.roots.push(path);
	const loaded = loadSourceModule(graph, path, provider, config, useConfig);
	return Result.ok(loaded);
}

// ===== Import Processing =====

function processImportDecl(graph: ModuleGraph, mod: Module, node: Node, provider: SourceProvider, config: ResolverConfig, useConfig: int32): void {
	const d = node.data as ImportDeclData;
	processImport(graph, mod, d.importSource, d.importNames, d.importAliases, node.location != null ? node.location.line : 0, false, provider, config, useConfig);
}

function hasImportSpecifier(d: CallExprData): boolean {
	return isImportKeyword(d.callee) && d.arguments.length > 0 && d.arguments[0].kind == NodeKind.StringLiteral;
}

export function collectImportCalls(program: Node): string[] {
	const specifiers: string[] = [];
	const visit = (n: Node): void => {
		if (n.kind == NodeKind.CallExpr) {
			if (hasImportSpecifier(n.data as CallExprData)) {
				const specifier = ((n.data as CallExprData).arguments[0].data as StringLiteralData).value;
				if (specifiers.indexOf(specifier) < 0) specifiers.push(specifier);
			}
		}
		forEachChild(n, visit);
	};
	visit(program);
	return specifiers;
}

export function isImportKeyword(callee: Node): boolean {
	return callee.kind == NodeKind.Identifier && (callee.data as IdentifierData).name == "import";
}

function processImport(graph: ModuleGraph, mod: Module, specifier: string, importNames: string[], importAliases: string[], line: int32, dynamic: boolean, provider: SourceProvider, config: ResolverConfig, useConfig: int32): void {

	if (useConfig == 0) {
		// Bare mode: skip std, resolve .ms only
		if (isStdImport(specifier)) return;

		const candidates = resolveImport(specifier, mod.path);
		let resolved = "";
		for (const candidate of candidates) {
			if (resolved == "") {
				const trySource = provideSource(provider, candidate);
				if (trySource.ok) {
					resolved = candidate;
				}
			}
		}

		if (resolved == "") {
			mod.errors.push(createModuleError(`Cannot resolve module '${specifier}'`, 0, 0, ErrorSeverity.Error));
			return;
		}
		resolved = moduleIdentity(resolved, config, provider);

		const entry = createImportEntry(importNames, importAliases, resolved, specifier, dynamic);
		mod.imports.push(entry);
		const preCircCount = graph.circularDeps.length;
		const _loadResult = loadModule(graph, resolved, provider, config, 0);
		// Enrich circular dep with import site info if a new cycle was just detected
		if (graph.circularDeps.length > preCircCount) {
			const lastDep = graph.circularDeps[graph.circularDeps.length - 1];
			lastDep.importLine = line;
			lastDep.importNames = importNames;
		}
	} else {
		// Config-aware mode: resolve all imports including std/
		const tResolve = loadStart();
		const candidates = resolveImportWithConfig(specifier, mod.path, config);

		let resolved = "";
		for (const candidate of candidates) {
			if (resolved == "") {
				const trySource = provideSource(provider, candidate);
				if (trySource.ok) {
					resolved = candidate;
				}
			}
		}

		if (resolved == "") {
			// std/ with empty stdPath: silently skip (handled externally)
			if (isStdImport(specifier) && config.stdPath.length == 0) return;
			const tierless = config.backend == Backend.Raiser ? raiserTierlessRefusal(specifier, importNames, mod.path, provider, config) : "";
			if (tierless != "") mod.errors.push(createModuleError(tierless, line, 0, ErrorSeverity.Error));
			else if (isMscImport(specifier) && config.stdPath.length > 0) mod.errors.push(createModuleError(`Cannot resolve module '${specifier}': msc/ names the sources under ${mscSourceRoot(config)}, beside the std of the msc that compiles, and an installed msc carries only the import closure of src/embed`, line, 0, ErrorSeverity.Error));
			else mod.errors.push(createModuleError(`Cannot resolve module '${specifier}'`, 0, 0, ErrorSeverity.Error));
			return;
		}
		resolved = moduleIdentity(resolved, config, provider);
		loadStop("load.resolve", tResolve);

		const entry = createImportEntry(importNames, importAliases, resolved, specifier, dynamic);
		mod.imports.push(entry);
		const preCircCount2 = graph.circularDeps.length;
		const _loadResult = loadModule(graph, resolved, provider, config, 1);
		if (graph.circularDeps.length > preCircCount2) {
			const lastDep2 = graph.circularDeps[graph.circularDeps.length - 1];
			lastDep2.importLine = line;
			lastDep2.importNames = importNames;
		}
	}
}

function raiserTierlessRefusal(specifier: string, importNames: string[], fromPath: string, provider: SourceProvider, config: ResolverConfig): string {
	const tiers: string[] = [];
	for (let i = 0; i < TIER_EXTENSIONS.length; i += 1) {
		const candidates = resolveImportWithConfig(specifier, fromPath, { ...config, extensions: [TIER_EXTENSIONS[i]] });
		if (candidates.some((c: string): boolean => provideSource(provider, c).ok)) tiers.push(TIER_NAMES[i]);
	}
	if (tiers.length == 0) return "";
	const names = importNames.map((n: string): string => `'${n}'`).join(", ");
	return raiserRefusal(names == "" ? `'${specifier}'` : `${names} from '${specifier}'`, "the module has no Raiser tier", tiers);
}

// ===== Convenience: Load from entry point =====

// Config-aware graph loading
export function loadModuleGraphWithConfig(entryPath: string, provider: SourceProvider, config: ResolverConfig): ModuleGraph {
	const graph = createModuleGraph();
	const _r = loadModule(graph, entryPath, provider, config, 1);
	return graph;
}

// Bare mode (no config) — skips std/, resolves .ms only
export function loadModuleGraph(entryPath: string, provider: SourceProvider, defines: DefineTable = createDefineTable()): ModuleGraph {
	const graph = createModuleGraph();
	// Dummy config — not used in bare mode (useConfig=0)
	const dummyExts: string[] = [];
	const dummyCfg: ResolverConfig = { backend: Backend.C, stdPath: "", searchPaths: [], extensions: dummyExts, aliasKeys: [], aliasValues: [], defines };
	const _r = loadModule(graph, entryPath, provider, dummyCfg, 0);
	return graph;
}

// ===== Tests =====

function makeEntry(path: string, source: string): MapEntry {
	return { entryPath: path, entrySource: source };
}

test "single file graph" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/src/a.ms", "const x = 1;"));
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	assert graph.modules.length == 1;
	assert graph.loadOrder.length == 1;
	assert graph.loadOrder[0] == "/src/a.ms";
	const mod = findModule(graph, "/src/a.ms");
	assert mod != null;
	assert mod.state == ModuleState.Ready;
	assert mod.source == "const x = 1;";
}

test "a C header's diagnostics are its module's errors" {
	const errs: ModuleError[] = [];
	const source = headerModuleSource("/tmp/msdiagtest/bad.h", createDefineTable(), resolveRuntimeDir(), createMapProvider([makeEntry("/tmp/msdiagtest/bad.h", "#include <nope/nada.h>\nint diagOk(void);\n")]), null, new HeaderFacts(), errs);
	assert source.indexOf("export extern function diagOk") >= 0;
	assert errs.length > 0;
	assert errs[0].message.indexOf("nada.h") >= 0;
	assert errs[0].message.indexOf("file not found") >= 0;
}

test "a runtime root without the compiler's C headers is one error that names the directory" {
	const root = canonicalModulePath(null, "/tmp") + "/msnostubs";
	ensureDir(root);
	const read = (runtimeRoot: string): ModuleError[] => {
		const errs: ModuleError[] = [];
		headerModuleSource("/tmp/msnostubs/size.h", createDefineTable(), runtimeRoot, createMapProvider([makeEntry("/tmp/msnostubs/size.h", "#include <stddef.h>\n#include <stdbool.h>\nsize_t sizeOf(void);\n")]), null, new HeaderFacts(), errs);
		return errs;
	};
	assert read(resolveRuntimeDir()).length == 0;
	const errs = read(root);
	assert errs.length == 1, errs.length.toString();
	assert errs[0].message.includes("'stddef.h' file not found") && errs[0].message.includes(`no directory ${root}/src/module/cparse/include`), errs[0].message;
}

test "an unreadable C header is an error of the module that imports it" {
	const graph = loadModuleGraph("/tmp/msmissing/main.ms", createMapProvider([makeEntry("/tmp/msmissing/main.ms", "import { ghost } from " + "\"./missing.h\";\n")]));
	const main = findModule(graph, "/tmp/msmissing/main.ms");
	assert main != null && main.errors.length == 1;
	assert main.errors[0].severity == ErrorSeverity.Error;
	assert main.errors[0].message.indexOf("missing.h") >= 0;
}

test "a bare C header specifier resolves beside the importing module" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/tmp/msbarespec/lib/api.h", "int bareOk(void);\n"));
	entries.push(makeEntry("/tmp/msbarespec/main.ms", "import { bareOk } from " + "\"lib/api.h\";\n"));
	const graph = loadModuleGraph("/tmp/msbarespec/main.ms", createMapProvider(entries));
	const header = findModule(graph, "/tmp/msbarespec/lib/api.h");
	assert header != null && header.source.indexOf("export extern function bareOk") >= 0;
}

test "a C header imported by two modules under two spellings is one module" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/tmp/msoneheader/foo.h", "typedef struct { int a; } Pair;\n"));
	entries.push(makeEntry("/tmp/msoneheader/main.ms", "import { Pair } from " + "\"./foo.h\";\nimport { x } from \"./sub/b\";\n"));
	entries.push(makeEntry("/tmp/msoneheader/sub/b.ms", "import { Pair } from " + "\"../foo.h\";\nexport const x = 1;\n"));
	const graph = loadModuleGraph("/tmp/msoneheader/main.ms", createMapProvider(entries));
	assert graph.modules.length == 3;
	const header = findModule(graph, "/tmp/msoneheader/foo.h");
	assert header != null && header.source.indexOf("@include(\"/tmp/msoneheader/foo.h\");") == 0;
}

test "a header two includers read differently is an error" {
	ensureDir("/tmp/msshape");
	writeFile("/tmp/msshape/cfg.h", "#ifndef CFG_H\n#define CFG_H\n#ifdef WIDE\ntypedef long long N;\n#else\ntypedef int N;\n#endif\n#endif\n");
	writeFile("/tmp/msshape/wide.h", "#define WIDE\n#include \"cfg.h\"\nN wide(void);\n");
	writeFile("/tmp/msshape/main.ms", "import { N } from " + "\"./cfg.h\";\nimport { wide } from \"./wide.h\";\n");
	const dir = canonicalModulePath(null, "/tmp/msshape");
	const graph = loadModuleGraph(dir + "/main.ms", createFileSystemProvider());
	const wide = findModule(graph, dir + "/wide.h");
	const cfg = findModule(graph, dir + "/cfg.h");
	assert wide != null && cfg != null;
	const all = wide.errors.concat(cfg.errors);
	assert all.length == 1, `${all.length}`;
	assert all[0].message.indexOf(`C header '${dir}/cfg.h' declares something different`) == 0, all[0].message;
}

test "a header another header includes is read with the search paths of its includer" {
	ensureDir("/tmp/mssearch/include/lib/sub");
	writeFile("/tmp/mssearch/include/lib/types.h", "#ifndef LT_H\n#define LT_H\ntypedef int Handle;\n#endif\n");
	writeFile("/tmp/mssearch/include/lib/sub/use.h", "#ifndef LU_H\n#define LU_H\n#include <lib/types.h>\nHandle useHandle(void);\n#endif\n");
	writeFile("/tmp/mssearch/include/lib/top.h", "#include <lib/types.h>\n#include <lib/sub/use.h>\n");
	writeFile("/tmp/mssearch/main.ms", "import { useHandle } from " + "\"./include/lib/top.h\";\n");
	const dir = canonicalModulePath(null, "/tmp/mssearch");
	const graph = loadModuleGraph(dir + "/main.ms", createFileSystemProvider());
	const use = findModule(graph, dir + "/include/lib/sub/use.h");
	assert use != null && use.errors.length == 0, use != null ? use.errors[0].message : "use.h not loaded";
	assert use.source.indexOf("export extern function useHandle(): Handle;") >= 0, use.source;
}

function platHeaderFor(os: string, cpu: string, errs: ModuleError[]): string {
	const header = "#if defined(_WIN32)\nint platWin(void);\n#elif defined(__APPLE__)\nint platApple(void);\n#else\nint platOther(void);\n#endif\n";
	return headerFor(os, cpu, header, errs);
}

function headerFor(os: string, cpu: string, header: string, errs: ModuleError[]): string {
	const defs = createDefineTable();
	initDefines(defs, "c", os, cpu, "drc", 0);
	return headerModuleSource("/tmp/mstarget/plat.h", defs, resolveRuntimeDir(), createMapProvider([makeEntry("/tmp/mstarget/plat.h", header)]), null, new HeaderFacts(), errs);
}

test "a C header takes the _WIN32 branch for a windows build" {
	const source = platHeaderFor("windows", "amd64", []);
	assert source.indexOf("extern function platWin") >= 0;
	assert source.indexOf("extern function platApple") < 0;
	assert source.indexOf("extern function platOther") < 0;
}

test "a C header takes neither the apple nor the windows branch for a linux build" {
	const source = platHeaderFor("linux", "arm64", []);
	assert source.indexOf("extern function platOther") >= 0;
	assert source.indexOf("extern function platApple") < 0;
	assert source.indexOf("extern function platWin") < 0;
}

test "a C header takes the __APPLE__ branch for a macos build" {
	const source = platHeaderFor("macos", "arm64", []);
	assert source.indexOf("extern function platApple") >= 0;
	assert source.indexOf("extern function platOther") < 0;
}

test "a C header reads a windows export macro that expands to __declspec" {
	const header = "#if defined(_WIN32)\n#define LIB_API __declspec(dllimport)\n#else\n#define LIB_API\n#endif\nLIB_API int addOne(int x);\n";
	const errs: ModuleError[] = [];
	const source = headerFor("windows", "amd64", header, errs);
	assert errs.length == 0;
	assert source.indexOf("extern function addOne") >= 0;
}

test "a C header reports a build target with no C model instead of guessing one" {
	const errs: ModuleError[] = [];
	const source = platHeaderFor("linux", "vax", errs);
	assert source.indexOf("extern function") < 0;
	assert errs.length == 1;
	assert errs[0].severity == ErrorSeverity.Error;
	assert errs[0].message.indexOf("--cpu=vax") >= 0;
}

function collectStdHeaderImports(dir: string, found: string[], scanned: int32[]): void {
	const fromQuote = "fr" + "om \"";
	const headerQuote = ".h" + "\"";
	for (const entry of readDir(dir)) {
		if (entry.endsWith("/")) {
			collectStdHeaderImports(dir + "/" + entry.slice(0, entry.length - 1), found, scanned);
			continue;
		}
		if (!(entry.endsWith(".ms") || entry.endsWith(".cms") || entry.endsWith(".jms") || entry.endsWith(".rms") || entry.endsWith(".wms"))) continue;
		scanned[0] = scanned[0] + 1;
		const src = try readFile(null, dir + "/" + entry) catch "";
		for (const line of src.split("\n")) {
			if (line.indexOf(fromQuote) >= 0 && line.indexOf(headerQuote) >= 0) found.push(`${dir}/${entry}: ${line}`);
		}
	}
}

test "no std module binds C by importing a header" {
	const root = resolveRuntimeDir();
	assert root != "";
	const found: string[] = [];
	const scanned: int32[] = [0];
	collectStdHeaderImports(root + "/std", found, scanned);
	assert scanned[0] > 100;
	assert found.length == 0;
}

test "A imports B chain" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/src/a.ms", "import { foo } from \"./b\";"));
	entries.push(makeEntry("/src/b.ms", "export function foo() { return 1; }"));
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	assert graph.modules.length == 2;
	// Topological: B before A (dependency loaded first)
	assert graph.loadOrder[0] == "/src/b.ms";
	assert graph.loadOrder[1] == "/src/a.ms";
	// A has import entry pointing to B
	const modA = findModule(graph, "/src/a.ms");
	assert modA != null;
	assert modA.imports.length == 1;
	assert modA.imports[0].sourcePath == "/src/b.ms";
}

test "circular import handled" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/src/a.ms", "import { b } from \"./b\";"));
	entries.push(makeEntry("/src/b.ms", "import { a } from \"./a\";"));
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	// Both modules loaded (circular doesn't crash)
	assert graph.modules.length == 2;
	// Both end up in Ready state
	const modA = findModule(graph, "/src/a.ms");
	const modB = findModule(graph, "/src/b.ms");
	assert modA != null;
	assert modB != null;
	assert modA.state == ModuleState.Ready;
	assert modB.state == ModuleState.Ready;
}

test "diamond dependency" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/src/a.ms", "import { b } from \"./b\"; import { c } from \"./c\";"));
	entries.push(makeEntry("/src/b.ms", "import { d } from \"./d\"; export const b = 1;"));
	entries.push(makeEntry("/src/c.ms", "import { d } from \"./d\"; export const c = 2;"));
	entries.push(makeEntry("/src/d.ms", "export const d = 3;"));
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	assert graph.modules.length == 4;
	// D should be loaded once (not duplicated)
	assert graph.loadOrder[0] == "/src/d.ms";
	assert graph.errors.length == 0;
}

test "missing module error" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/src/a.ms", "import { x } from \"./missing\";"));
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	const mod = findModule(graph, "/src/a.ms");
	assert mod != null;
	assert mod.errors.length > 0;
}

test "std import skipped" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/src/a.ms", "import { test } from \"std/testing\"; const x = 1;"));
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	assert graph.modules.length == 1;
	const mod = findModule(graph, "/src/a.ms");
	assert mod != null;
	assert mod.imports.length == 0;
}

test "no duplicate loading" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/src/a.ms", "import { x } from \"./b\"; import { y } from \"./b\";"));
	entries.push(makeEntry("/src/b.ms", "export const x = 1; export const y = 2;"));
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	assert graph.modules.length == 2;
}

test "an absolute import with an explicit extension loads the module it names" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry(
		"/src/a.ms",
		"import { x } from \"/vendor/m.ms\"; import { y } from \"/vendor/pkg/index.ms\";",
	));
	entries.push(makeEntry("/vendor/m.ms", "export const x = 1;"));
	entries.push(makeEntry("/vendor/pkg/index.ms", "export const y = 2;"));
	const provider = createMapProvider(entries);
	const graph = loadModuleGraphWithConfig("/src/a.ms", provider, createDefaultConfig(Backend.C, ""));
	assert graph.modules.length == 3;
	const mod = findModule(graph, "/src/a.ms");
	assert mod != null;
	assert mod.errors.length == 0;
	assert mod.imports[0].sourcePath == "/vendor/m.ms";
	assert mod.imports[1].sourcePath == "/vendor/pkg/index.ms";
}

test "a module loaded for a backend is parsed as that backend's build" {
	const app = "when (c) { import { x } from \"/vendor/c.ms\"; } else { import { x } from \"/vendor/js.ms\"; }";
	const backends: Backend[] = [Backend.C, Backend.JS, Backend.Wasm];
	const picked: string[] = ["/vendor/c.ms", "/vendor/js.ms", "/vendor/c.ms"];
	for (let i = 0; i < backends.length; i++) {
		const entries: MapEntry[] = [];
		entries.push(makeEntry("/src/a.ms", app));
		entries.push(makeEntry("/vendor/c.ms", "export const x = 1;"));
		entries.push(makeEntry("/vendor/js.ms", "export const x = 2;"));
		const graph = loadModuleGraphWithConfig("/src/a.ms", createMapProvider(entries), createDefaultConfig(backends[i], ""));
		const mod = findModule(graph, "/src/a.ms");
		assert mod != null && mod.errors.length == 0 && mod.imports.length == 1;
		assert mod.imports[0].sourcePath == picked[i], `${picked[i]}: ${mod.imports[0].sourcePath}`;
	}
}

function importsHeaderModule(appSource: string): boolean {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/src/app.ms", appSource));
	entries.push(makeEntry("/src/lib.h", "void foo(int x);"));
	const graph = loadModuleGraph("/src/app.ms", createMapProvider(entries));
	const app = findModule(graph, "/src/app.ms");
	const lib = findModule(graph, "/src/lib.h");
	return graph.errors.length == 0 && app != null && app.source == appSource && app.imports.length == 1
		&& app.imports[0].sourcePath == "/src/lib.h" && lib != null && lib.source.indexOf("export extern function foo") >= 0;
}

test "a C header imported in single quotes is a module" {
	assert importsHeaderModule("import { foo } from './lib.h';");
}

test "a C header imported with spaces and a tab before the specifier is a module" {
	assert importsHeaderModule("import { foo } from  \t\"./lib.h\";");
}

test "a module that imports a C header keeps its own source" {
	assert importsHeaderModule("// é — 👍 日本\nimport { foo } from \"./lib.h\";\nconst x = foo;");
}

test "parse error recorded" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/src/a.ms", "const x = ;"));
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	const mod = findModule(graph, "/src/a.ms");
	assert mod != null;
	assert mod.errors.length > 0;
	assert mod.state == ModuleState.Ready;
}

test "loadOrder is topological" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/src/main.ms", "import { a } from \"./a\";"));
	entries.push(makeEntry("/src/a.ms", "import { b } from \"./b\"; export const a = 1;"));
	entries.push(makeEntry("/src/b.ms", "export const b = 2;"));
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/main.ms", provider);
	assert graph.loadOrder[0] == "/src/b.ms";
	assert graph.loadOrder[1] == "/src/a.ms";
	assert graph.loadOrder[2] == "/src/main.ms";
}

test "the evaluation order is the load order while no import is type-only, through cycles and import()" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/src/main.ms", "import { a } from \"./a\"; import { c } from \"./c\"; export const m = 0; async function f(): Promise<void> { await import(\"./lazy\"); }"));
	entries.push(makeEntry("/src/a.ms", "import { b } from \"./b\"; import { m } from \"./main\"; export const a = 1;"));
	entries.push(makeEntry("/src/b.ms", "import { a } from \"./a\"; export const b = 2;"));
	entries.push(makeEntry("/src/c.ms", "import { b } from \"./b\"; export const c = 3;"));
	entries.push(makeEntry("/src/lazy.ms", "import { c } from \"./c\"; import { d } from \"./d\"; export const l = 4;"));
	entries.push(makeEntry("/src/d.ms", "export const d = 5;"));
	const graph = loadModuleGraph("/src/main.ms", createMapProvider(entries));
	assert graph.roots.join(",") == "/src/main.ms";
	assert graph.loadOrder.join(",") == "/src/b.ms,/src/a.ms,/src/c.ms,/src/d.ms,/src/lazy.ms,/src/main.ms";
	assert evaluationOrder(graph, graph.loadOrder).join(",") == graph.loadOrder.join(",");
}

test "module source stored" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/src/a.ms", "const x = 42;"));
	const provider = createMapProvider(entries);
	const graph = loadModuleGraph("/src/a.ms", provider);
	const mod = findModule(graph, "/src/a.ms");
	assert mod != null;
	assert mod.source == "const x = 42;";
}

// ===== Header-Inline Cache Wrapper Tests =====
//
// These exercise the WRAPPER (engagement gating, hit short-circuit, dep
// harvest, store conditions) against an injected fake cache; the disk
// mechanics (entry format, dep verification, marker GC) live in
// compiler/cache.ms Layer 5 tests. Restore the null registration after each
// test so later tests in the binary run cache-neutral.

function unregisterHeaderCacheForTest(): void {
	registerHeaderCache(null as unknown as HeaderCacheKeyFn, null as unknown as HeaderCacheLookupFn, null as unknown as HeaderCacheStoreFn);
}

const hcwDir = "/tmp/mshcw-" + String(Math.floor(Math.random() * 1000000000));

function cachingProvider(): SourceProvider {
	const provider = createFileSystemProvider();
	provider.cacheDir = hcwDir;
	return provider;
}

test "header cache wrapper: miss stores deps+output, hit short-circuits" {
	ensureDir(hcwDir);
	writeFile(hcwDir + "/a.h", "extern int hcwA(void);\n");
	let storedKey = "";
	let storedDeps: string[] = [];
	let storedOut = "";
	registerHeaderCache(
		(_s: string, _h: string, _t: string, _stamp: string) => "KHCW",
		(_dir: string, _stamp: string, k: string) => Result.ok(k == "KHCW" && storedOut != "" ? storedOut : ""),
		(_dir: string, _stamp: string, k: string, d: string[], o: string) => { storedKey = k; storedDeps = d; storedOut = o; }
	);
	const cold = cachingProvider();
	const out1 = headerModuleSource(hcwDir + "/a.h", createDefineTable(), resolveRuntimeDir(), cold, null, new HeaderFacts(), []);
	assert storedKey == "KHCW";
	assert storedOut.endsWith("\n" + out1), storedOut;
	assert out1.indexOf("export extern function hcwA") >= 0;
	let sawCompanionProbe = false;
	for (const d of storedDeps) {
		if (d == hcwDir + "/a.c\t-") sawCompanionProbe = true;
	}
	assert sawCompanionProbe, storedDeps.join(",");
	const warm = cachingProvider();
	const out2 = headerModuleSource(hcwDir + "/a.h", createDefineTable(), resolveRuntimeDir(), warm, null, new HeaderFacts(), []);
	assert out2 == out1;
	assert cold.headers.n == 1 && cold.headers.hits == 0;
	assert warm.headers.n == 1 && warm.headers.hits == 1;
	unregisterHeaderCacheForTest();
}

test "header cache wrapper: an entry carries the complete structs of its header" {
	ensureDir(hcwDir);
	writeFile(hcwDir + "/s.h", "typedef struct { long size; int v; } HcwS;\n");
	let storedOut = "";
	registerHeaderCache(
		(_s: string, _h: string, _t: string, _stamp: string) => "KHCWS",
		(_dir: string, _stamp: string, k: string) => Result.ok(k == "KHCWS" && storedOut != "" ? storedOut : ""),
		(_dir: string, _stamp: string, _k: string, _d: string[], o: string) => { storedOut = o; }
	);
	const out1 = headerModuleSource(hcwDir + "/s.h", createDefineTable(), resolveRuntimeDir(), cachingProvider(), null, new HeaderFacts(), []);
	const t = headerTarget(createDefineTable());
	const key = completeStructKey(`${t.os}-${t.cpu}`, "HcwS", ["size", "v"], [t.longSize == 4 ? "int32" : "int64", "int32"]);
	assert storedOut.startsWith("1\n" + key + "\n"), storedOut;
	assert headerModuleSource(hcwDir + "/s.h", createDefineTable(), resolveRuntimeDir(), cachingProvider(), null, new HeaderFacts(), []) == out1;
	unregisterHeaderCacheForTest();
}

test "header cache wrapper: diagnostics-producing runs are not stored" {
	ensureDir(hcwDir);
	writeFile(hcwDir + "/bad.h", "#include <nope/nada.h>\nint hcwBad(void);\n");
	let storeCalls = 0;
	registerHeaderCache(
		(_s: string, _h: string, _t: string, _stamp: string) => "KERR",
		(_dir: string, _stamp: string, _k: string) => Result.ok(""),
		(_dir: string, _stamp: string, _k: string, _d: string[], _o: string) => { storeCalls = storeCalls + 1; }
	);
	const errs: ModuleError[] = [];
	headerModuleSource(hcwDir + "/bad.h", createDefineTable(), resolveRuntimeDir(), cachingProvider(), null, new HeaderFacts(), errs);
	assert errs.length > 0;
	assert storeCalls == 0;
	unregisterHeaderCacheForTest();
	removeAll(hcwDir);
}

test "header cache wrapper: map providers bypass the cache" {
	const entries: MapEntry[] = [];
	entries.push(makeEntry("/virt/b.h", "extern int vB(void);\n"));
	registerHeaderCache(
		(_s: string, _h: string, _t: string, _stamp: string) => "KMAP",
		(_dir: string, _stamp: string, _k: string) => Result.ok("SHOULD-NEVER-SERVE"),
		(_dir: string, _stamp: string, _k: string, _d: string[], _o: string) => {}
	);
	const out = headerModuleSource("/virt/b.h", createDefineTable(), resolveRuntimeDir(), createMapProvider(entries), null, new HeaderFacts(), []);
	assert out.indexOf("SHOULD-NEVER-SERVE") < 0;
	assert out.indexOf("extern function vB") >= 0;
	unregisterHeaderCacheForTest();
}

test "every header an #include reaches is read through the compile's System, one that only defines macros included" {
	const machine = machineSystem();
	const served = new HashMap<string, string>();
	served.set("/virtsys/a.h", "#include \"b.h\"\ntypedef struct { int x[B_WIDTH]; } SysA;\n");
	served.set("/virtsys/b.h", "#pragma once\n#define B_WIDTH 7\n");
	const read: string[] = [];
	const system: System = {
		...machine,
		readFile: (path: string): Result<string, IoError> => {
			read.push(path);
			const text = served.get(path);
			return text != null ? Result.ok(text) : machine.readFile(path);
		},
	};
	const errs: ModuleError[] = [];
	const out = headerModuleSource("/virtsys/a.h", createDefineTable(), resolveRuntimeDir(), createFileSystemProvider(system), null, new HeaderFacts(), errs);
	assert errs.length == 0, errs.map((e: ModuleError): string => e.message).join("; ");
	assert read.includes("/virtsys/b.h"), read.join(", ");
	assert out.indexOf("SysA") >= 0, out;
}
