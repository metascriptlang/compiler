// LSP Handlers — Completion, completion resolve, import path/name completion.

import { asString } from "std/serialize/json/accessors";
import { TransAmDb, createTransAmDb, dbSetFileText, dbParse, dbTypeCheck, dbEnsureModuleExports, dbEnsurePrelude, dbResolveImport, dbSetStdPath, dbSetGlobalImports } from "../../transam/index";
import { resolveRuntimeDir } from "../../../utils/path";
import { readDir } from "std/fs";
import {
	lspJsonString,
	lspDecodeParams,
	lspJsonOf,
	lspJsonItems,
	lspUriToPath, dirname,
	lspResponse
} from "../protocol";
import { JsonValue } from "std/serialize/json/types";
import { stringify } from "std/serialize/json/stringify";
import {
	lspFmtCompletionItem, lspFmtMultiLineTextEdit,
} from "../format";
import {
	sgTypeToString, sgDetectCompletionContext, sgGetPrefix, sgGetCompletionCandidates, sgFilterUnprefixedCandidates, sgCompleteLocals,
	sgExtractDocComment, sgBuiltinDoc,
	sgFindImportBySource, sgExtractImportPath, sgExtractImportSource, sgExtractExistingImportNames,
	sgComputeImportEdit, sgQueryAtPosition, sgQueryContextualTypeAt, sgStringLiteralValues, sgObjectFieldPathAST, sgCompleteObjectFields,
	findEnclosingObjectLiteral, findNodeAtPosition,
	SgSuggest, SgCompletionKind
} from "../../../checker/suggest";
import { CheckerContext, findModuleExports, isCancelled, extensionsOf } from "../../../checker/context";
import { sharedPreludeOwns } from "../../../checker/checkPass";
import { defaultGlobalImports } from "../../../checker/prelude";
import { completionSources } from "../projectUniverse";
import { requestCancel, resetCancel } from "../../transam/cancel";
import { sgJsxSiteAt, sgCompleteJsx, sgFieldDeclLine } from "../../../checker/suggest";
import { handleDidOpen, handleDidChange, handleDidClose } from "./lifecycle";
import { recordImportsForFile } from "./diagnostics";
import { SymbolFlag, hasFlag, lookupLocal } from "../../../checker/symbol";
import { createTypeRef } from "../../../checker/types";
import { Node, MemberExprData, ObjectLiteralData, VariableDeclData, NodeKind, Type, Symbol, SymbolKind } from "../../../ast/node";
import { forEachChild } from "../../../ast/visitor";
import { lineOffset, LineIndex } from "../../../utils/sourceLines";
import { lspPositionIn } from "../position";
import { isMsModuleExtension, stripMsModuleExtension } from "../../../module/resolver";
import {
	dbGetSource, lspExtractPosition, lspEnsureFileLoaded, lspInvalidParams,
	lspHasBuiltinDoc,
	CompletionCache, CompletionSnapshot, createCompletionCache, LspCursorParams, completionCacheServes,
	completionSnapshotOf, completionSnapshotCurrent, fillCompletionCache, markDocumentOpen, markDocumentClosed,
} from "./shared";


class PrebuiltCompletion {
	snapshot: CompletionSnapshot;
	candidates: SgSuggest[];
}

let _prebuiltCache: HashMap<string, PrebuiltCompletion> = new HashMap<string, PrebuiltCompletion>();
const PREBUILT_CAPACITY = 10;

const STMT_KEYWORDS: string[] = ["actor", "assert", "async", "await", "break", "case", "catch", "class", "const", "continue", "converter", "default", "defer", "do", "else", "enum", "export", "extern", "false", "finally", "for", "function", "if", "import", "interface", "let", "macro", "match", "move", "new", "null", "quote", "return", "sizeof", "static", "struct", "super", "switch", "template", "test", "this", "throw", "true", "try", "type", "typeof", "undefined", "unreachable", "var", "when", "while"];
const TYPE_KEYWORDS: string[] = ["char", "cstring", "distinct", "double", "float", "float32", "float64", "int", "int16", "int32", "int64", "int8", "keyof", "never", "ref", "typeof", "uint16", "uint32", "uint64", "uint8", "unknown", "void"];
const KEYWORD_COMPLETION_KIND = 14;
const STRING_LITERAL_COMPLETION_KIND = 21;

function lspKeywordItems(kind: SgCompletionKind, prefix: string): string[] {
	const words = kind == SgCompletionKind.TypeAnnotation ? TYPE_KEYWORDS : STMT_KEYWORDS;
	const result: string[] = [];
	for (const w of words) {
		if (prefix.length > 0 && !w.startsWith(prefix)) continue;
		result.push(lspFmtCompletionItem(w, KEYWORD_COMPLETION_KIND, "keyword", "15", false, "", "", ""));
	}
	return result;
}

export function prebuildCompletionCache(db: TransAmDb, path: string, uri: string): void {
	const ctx = dbTypeCheck(db, path);
	if (ctx == null) return;
	const snapshot = completionSnapshotOf(db, ctx);
	const candidates = sgGetCompletionCandidates(ctx, SgCompletionKind.Identifier, "", null);
	if (isCancelled(db.cancelCtx, snapshot.cancelVersion) || db.revision.value != snapshot.revision) return;
	// Evict oldest if at capacity (simple: clear all — LRU is overkill for 10 entries)
	if (_prebuiltCache.size >= PREBUILT_CAPACITY) {
		_prebuiltCache = new HashMap<string, PrebuiltCompletion>();
	}
	_prebuiltCache.set(uri, { snapshot, candidates });
}

export function forgetPrebuiltCompletion(uri: string): void {
	_prebuiltCache.delete(uri);
}

// ===== Object Literal Type Resolution (AST-Based) =====

// Nodes from root down to target, both included; empty when target is not under root.
function lspPathTo(root: Node, target: Node): Node[] {
	const path: Node[] = [];
	lspCollectPath(root, target, path);
	return path;
}

function lspCollectPath(node: Node, target: Node, path: Node[]): boolean {
	path.push(node);
	if (node == target) return true;
	let found = false;
	forEachChild(node, (child: Node): void => {
		if (!found && lspCollectPath(child, target, path)) found = true;
	});
	if (!found) path.pop();
	return found;
}

// Find the root struct type for an object literal: the outermost ObjectLiteral around the
// cursor (`{ fmt: { | } }` gives the outer one) and the VariableDecl it initializes, whose
// declared type sgRecords holds.
function lspFindObjectLiteralTypeAST(program: Node, line: int32, col: int32, ctx: CheckerContext): Type | null {
	const innermost = findEnclosingObjectLiteral(program, line, col);
	if (innermost == null) return null;
	const path = lspPathTo(program, innermost);
	let root = 0;
	while (root < path.length && path[root].kind != NodeKind.ObjectLiteral) root++;
	if (root == 0 || root == path.length) return null;
	const varDecl = path[root - 1];
	if (varDecl.kind != NodeKind.VariableDecl) return null;
	const vd = varDecl.data as VariableDeclData;
	if (vd.initializer != path[root]) return null;
	// Use nameLocation (identifier position), not node location (keyword position)
	const sg = sgQueryAtPosition(ctx, vd.nameLocation.line, vd.nameLocation.column);
	if (sg != null) return sg.symType;
	return null;
}

// ===== Completion =====

function lspCompletionItemKind(kind: SymbolKind, isMutable: boolean): number {
	// Const variables -> Constant (21), let/var -> Variable (6)
	if (kind == SymbolKind.Variable) {
		if (isMutable) return 6;
		return 21;
	}
	return match (kind) {
		SymbolKind.Function => 3,
		SymbolKind.Method => 2,
		SymbolKind.Parameter => 6,
		SymbolKind.Class => 7,
		SymbolKind.Actor => 7,
		SymbolKind.Interface => 8,
		SymbolKind.Enum => 13,
		SymbolKind.TypeAlias => 7,   // Class — TS-Go maps type names to Class
		SymbolKind.Property => 5,
		SymbolKind.Module => 9,
		_ => 6,
	};
}

// Reverse-resolve a module path to an import specifier.
// e.g., "/Users/le/project/std/build.ms" -> "std/build"
//       "/Users/le/project/src/foo.ms" -> "./foo" (relative to currentPath)
function lspModulePathToImportSpec(db: TransAmDb, currentPath: string, targetPath: string): string {
	// std/ modules: strip stdPath prefix, extension, and /index suffix
	if (db.stdPath.length > 0 && targetPath.length > db.stdPath.length && targetPath.slice(0, db.stdPath.length) == db.stdPath) {
		let spec = targetPath.slice(db.stdPath.length - 3, targetPath.length); // keep "std/..."
		// Strip .ms/.cms extension
		if (spec.length > 3 && spec.slice(spec.length - 3, spec.length) == ".ms") spec = spec.slice(0, spec.length - 3);
		if (spec.length > 4 && spec.slice(spec.length - 4, spec.length) == ".cms") spec = spec.slice(0, spec.length - 4);
		// Strip /index suffix
		if (spec.length > 6 && spec.slice(spec.length - 6, spec.length) == "/index") spec = spec.slice(0, spec.length - 6);
		return spec;
	}
	// Relative path: compute from currentPath's directory
	const currentDir = dirname(currentPath);
	if (targetPath.length > currentDir.length && targetPath.slice(0, currentDir.length) == currentDir) {
		let rel = "./" + targetPath.slice(currentDir.length + 1, targetPath.length);
		if (rel.length > 3 && rel.slice(rel.length - 3, rel.length) == ".ms") rel = rel.slice(0, rel.length - 3);
		if (rel.length > 4 && rel.slice(rel.length - 4, rel.length) == ".cms") rel = rel.slice(0, rel.length - 4);
		if (rel.length > 6 && rel.slice(rel.length - 6, rel.length) == "/index") rel = rel.slice(0, rel.length - 6);
		return rel;
	}
	return targetPath;
}

// The sources an auto-import offers: every project source but the current file and the modules
// the prelude brings into scope. A global import names the same module from every importer, as
// dbSetGlobalImports resolves the project's from the prelude.
function lspAutoImportSources(db: TransAmDb, sources: string[], currentPath: string): string[] {
	const prelude = db.preludeCtx;
	const globals = new HashSet<string>();
	if (prelude != null) {
		for (const specifier of defaultGlobalImports()) globals.add(dbResolveImport(db, "virtual:prelude", specifier));
		for (const global of db.globalImports) globals.add(global.path);
	}
	const offered: string[] = [];
	for (const modulePath of sources) {
		if (modulePath == currentPath || globals.has(modulePath) || sharedPreludeOwns(prelude, modulePath)) continue;
		offered.push(modulePath);
	}
	return offered;
}

// An item's data carries all completionItem/resolve reads, tab-separated, so a resolve after
// later edits, or after another project's request, answers from the completed file as it is
// then: `scope` path, declaring module, line, name, container, built-in doc; `module` or
// `prelude` path, exporting module, name, import specifier.
const RESOLVE_SCOPE = "scope";
const RESOLVE_MODULE = "module";
const RESOLVE_PRELUDE = "prelude";

// The file a completion item was listed for, which picks the project a resolve runs in.
interface LspCompletionItemData {
	data: string | null;
}

export function completionResolvePath(params: JsonValue): string {
	const item = lspDecodeParams<LspCompletionItemData>(params);
	const data = item.ok ? item.value.data : null;
	const fields = data != null ? data.split("\t") : [];
	return fields.length > 1 ? fields[1] : "";
}

// An auto-import item lists its name, kind and module; completionItem/resolve adds its type
// and the import edit.
function lspAutoImportItem(path: string, name: string, kind: SymbolKind, sortText: string, importSpec: string, exportModule: string, fromPrelude: boolean): string {
	const data = [fromPrelude ? RESOLVE_PRELUDE : RESOLVE_MODULE, path, exportModule, name, importSpec].join("\t");
	return lspFmtCompletionItem(name, lspCompletionItemKind(kind, false), "", sortText, false, "", "", "", data, importSpec);
}

function lspCrossModuleCandidates(
	db: TransAmDb, prefix: string, currentPath: string,
	program: Node, kind: SgCompletionKind, inScopeSet: HashSet<string>, sources: string[]
): string[] {
	const items: string[] = [];
	if (db.exportRegistry == null) return items;
	const isTypeCtx = kind == SgCompletionKind.TypeAnnotation;

	for (const modulePath of sources) {
		const entry = findModuleExports(db.exportRegistry, modulePath);
		if (entry == null) continue;
		const importSpec = lspModulePathToImportSpec(db, currentPath, entry.modulePath);
		const sortText = sgFindImportBySource(program, importSpec) != null ? "20" : "25";

		for (let si = 0; si < entry.symbols.length; si = si + 1) {
			const sym = entry.symbols[si];
			if (sym.name.length == 0) continue;
			// Skip extension methods — they only appear via member access
			if (sym.ext != null) continue;
			// Prefix filter
			if (prefix.length > 0 && prefix.length > sym.name.length) continue;
			if (prefix.length > 0 && sym.name.slice(0, prefix.length) != prefix) continue;
			// Skip if already in scope — O(1) Set lookup
			if (inScopeSet.has(sym.name)) continue;
			// Type context: only suggest type-like symbols
			if (isTypeCtx) {
				const k = sym.sym.symbolKind;
				if (k != SymbolKind.Interface && k != SymbolKind.Class
					&& k != SymbolKind.Actor && k != SymbolKind.Enum && k != SymbolKind.TypeAlias) continue;
			}
			items.push(lspAutoImportItem(currentPath, sym.name, sym.sym.symbolKind, sortText, importSpec, entry.modulePath, false));
		}
	}

	// Also search prelude symbols (available even without explicit imports).
	// These are always in scope via globalImports — suggest with auto-import if not already imported.
	if (db.preludeCtx != null && db.preludeCtx.table != null && db.preludeCtx.table.current != null) {
		// Build extension name set to filter prelude extensions from standalone suggestions
		const preludeExtNames: HashSet<string> = new HashSet<string>();
		if (db.preludeCtx.extensionRegistry != null) {
			for (const m of extensionsOf(db.preludeCtx.extensionRegistry)) {
				preludeExtNames.add(m.methodName);
			}
		}
		for (const sym of db.preludeCtx.table.current.symbols.values()) {
			if (sym.name.length == 0) continue;
			if (!hasFlag(sym, SymbolFlag.Exported)) continue;
			// Skip extension methods — they only appear via member access
			if (preludeExtNames.has(sym.name)) continue;
			if (prefix.length > 0 && prefix.length > sym.name.length) continue;
			if (prefix.length > 0 && sym.name.slice(0, prefix.length) != prefix) continue;
			if (inScopeSet.has(sym.name)) continue;
			if (isTypeCtx) {
				if (sym.symbolKind != SymbolKind.Interface && sym.symbolKind != SymbolKind.Class
					&& sym.symbolKind != SymbolKind.Actor && sym.symbolKind != SymbolKind.Enum && sym.symbolKind != SymbolKind.TypeAlias) continue;
			}
			// Determine import spec from symbol's modulePath
			const modPath = sym.modulePath != null ? sym.modulePath : "";
			if (modPath == "" || modPath == currentPath) continue;
			items.push(lspAutoImportItem(currentPath, sym.name, sym.symbolKind, "22", lspModulePathToImportSpec(db, currentPath, modPath), modPath, true));
		}
	}

	return items;
}

export function handleCompletion(id: string, params: JsonValue, db: TransAmDb, cache: CompletionCache, entryRoots: string[] | null = null): string {
	const t0 = performance.now();
	const cursor = lspExtractPosition(params, db);
	if (!cursor.ok) return lspInvalidParams(id, "textDocument/completion", cursor.error);
	const pos = cursor.value;
	const path = lspUriToPath(pos.uri);
	const source = dbGetSource(db, path);
	if (source == "") return lspResponse(id, "[]");

	const prefix = sgGetPrefix(source, pos.line, pos.col);

	const program = dbParse(db, path);
	if (program == null) return lspResponse(id, "[]");

	// Inside a JSX opening tag: the tag from IntrinsicElements plus the names in scope, an
	// attribute from the props type only.
	const jsxSite = sgJsxSiteAt(program, source, pos.line, pos.col + 1);
	if (jsxSite != null && !jsxSite.afterTagDot) {
		const jsxCtx = dbTypeCheck(db, path);
		if (jsxCtx == null) return lspResponse(id, "[]");
		const jsxItems = formatJsxCompletionItems(sgCompleteJsx(jsxCtx, jsxSite, prefix), db, path, program);
		if (jsxSite.onTag) {
			for (const item of formatCompletionItemsArray(sgGetCompletionCandidates(jsxCtx, SgCompletionKind.Identifier, prefix, null, null), db, path)) jsxItems.push(item);
		}
		return lspResponse(id, joinJsonItems(jsxItems));
	}

	// AST-based context detection FIRST — import contexts bypass all caches
	const kind = jsxSite != null ? SgCompletionKind.MemberAccess
		: sgDetectCompletionContext(program, pos.line, pos.col + 1, source);

	// ImportPath: scan filesystem for matching modules
	if (kind == SgCompletionKind.ImportPath) {
		const importItems = lspCompleteImportPath(source, pos, db, path);
		return lspResponse(id, joinJsonItems(importItems));
	}

	// ImportName: suggest exported symbols from the resolved module
	if (kind == SgCompletionKind.ImportName) {
		const importNameItems = lspCompleteImportName(program, source, pos, db, path);
		return lspResponse(id, joinJsonItems(importNameItems));
	}

	// StringLiteral: the contextual type's literals, nothing from the identifier scope.
	// The quotes are typed already, so each label is the insert text. The record
	// order is the sort order (the held kinds of a `typeof` operand come first).
	if (kind == SgCompletionKind.StringLiteral) {
		const ctx = dbTypeCheck(db, path);
		const items: string[] = [];
		if (ctx != null) {
			const values = sgStringLiteralValues(ctx, program, pos.line, pos.col + 1);
			for (let i = 0; i < values.length; i += 1) {
				items.push(lspFmtCompletionItem(values[i], STRING_LITERAL_COMPLETION_KIND, "\"" + values[i] + "\"", String(1000 + i), false, "", "", ""));
			}
		}
		return lspResponse(id, joinJsonItems(items));
	}

	// ObjectField: suggest struct fields only (no global scope fallthrough)
	if (kind == SgCompletionKind.ObjectField) {
		const ctx = dbTypeCheck(db, path);
		if (ctx != null) {
			const snapshot = completionSnapshotOf(db, ctx);
			// The checker records every object literal's contextual type at the
			// literal's own '{'. Resolving the INNERMOST literal that way needs no
			// field path and works in argument/return/nested position; the
			// declaration walk below stays as the fallback.
			const innerObj = findEnclosingObjectLiteral(program, pos.line, pos.col + 1);
			if (innerObj != null) {
				let innerSg = sgQueryContextualTypeAt(ctx, innerObj.location.line, innerObj.location.column);
				if (innerSg == null) {
					innerSg = sgQueryAtPosition(ctx, innerObj.location.line, innerObj.location.column);
				}
				if (innerSg != null && innerSg.symType != null) {
					const innerKeys = (innerObj.data as ObjectLiteralData).keys;
					const emptyPath: string[] = [];
					const innerCands = sgCompleteObjectFields(ctx, prefix, innerSg.symType, emptyPath, innerKeys);
					if (innerCands.length > 0) {
						const innerItems = formatCompletionItemsArray(innerCands, db, path);
						fillCompletionCache(cache, snapshot, pos, kind as int32, prefix, innerItems);
						return lspResponse(id, joinJsonItems(innerItems));
					}
				}
			}
			const fieldPath = sgObjectFieldPathAST(program, pos.line, pos.col + 1);
			const enclosingObj = findEnclosingObjectLiteral(program, pos.line, pos.col + 1);
			let existingKeys: string[] = [];
			if (enclosingObj != null && enclosingObj.kind == NodeKind.ObjectLiteral) {
				existingKeys = (enclosingObj.data as ObjectLiteralData).keys;
			}
			const rootType = lspFindObjectLiteralTypeAST(program, pos.line, pos.col + 1, ctx);
			if (rootType != null) {
				const objCandidates = sgCompleteObjectFields(ctx, prefix, rootType, fieldPath, existingKeys);
				const objItems = formatCompletionItemsArray(objCandidates, db, path);
				fillCompletionCache(cache, snapshot, pos, kind as int32, prefix, objItems);
				return lspResponse(id, joinJsonItems(objItems));
			}
		}
		return lspResponse(id, "[]");
	}

	const offersImports = kind == SgCompletionKind.Identifier || kind == SgCompletionKind.TypeAnnotation;
	const sources = offersImports ? lspAutoImportSources(db, completionSources(db, entryRoots != null ? entryRoots : [], path), path) : [];
	for (const modulePath of sources) dbEnsureModuleExports(db, modulePath);

	const reuseScope = completionCacheServes(cache, pos, kind as int32, prefix) && completionSnapshotCurrent(cache.snapshot, db, path);
	if (reuseScope && !offersImports && prefix == cache.prefix) return lspResponse(id, joinJsonItems(cache.items));

	const ctx = dbTypeCheck(db, path);
	if (ctx == null) {
		// Type check failed (incomplete code) — still try cross-module/prelude suggestions
		if (offersImports) {
			const emptyScope: HashSet<string> = new HashSet<string>();
			const fallbackItems = lspCrossModuleCandidates(db, prefix, path, program, kind, emptyScope, sources);
			for (const kwItem of lspKeywordItems(kind, prefix)) {
				fallbackItems.push(kwItem);
			}
			if (fallbackItems.length > 0) return lspResponse(id, joinJsonItems(fallbackItems));
		}
		return lspResponse(id, "[]");
	}

	const snapshot = completionSnapshotOf(db, ctx);

	// For MemberAccess, resolve receiver type via symRecords.
	// Works for both simple (config.) and nested (config.fmt.) chains:
	// scan backward from cursor to find the last `.`, then query the token before it.
	let receiverType: Type | null = null;
	let staticOwner: Symbol | null = null;
	if (kind == SgCompletionKind.MemberAccess) {
		// Find the dot position by scanning source backward from cursor
		const lineStart = lineOffset(source, pos.line);
		let dotCol = pos.col; // 0-based col of cursor
		while (dotCol > 0 && source.byteAt(lineStart + dotCol - 1) != ".".code) {
			dotCol = dotCol - 1;
		}
		// dotCol: scan stopped here. byteAt(lineStart + dotCol - 1) === "."
		// So dot is at 0-based col (dotCol - 1), char before dot at 0-based col (dotCol - 2)
		// sgQueryAtPosition uses 1-based col -> (dotCol - 2) + 1 = dotCol - 1
		if (dotCol > 1) {
			const sg = sgQueryAtPosition(ctx, pos.line, dotCol - 1);
			if (sg != null) {
				receiverType = sg.symType;
				if (sg.kind == SymbolKind.TypeAlias || sg.kind == SymbolKind.Class
					|| sg.kind == SymbolKind.Actor || sg.kind == SymbolKind.Interface || sg.kind == SymbolKind.Struct) {
					receiverType = createTypeRef(sg.name);
					staticOwner = sg.sym;
				}
			}
		}
		// Fallback: try AST-based lookup
		if (receiverType == null) {
			const node = findNodeAtPosition(program, pos.line, pos.col + 1);
			if (node != null && node.kind == NodeKind.MemberExpr) {
				const md = node.data as MemberExprData;
				if (md.object != null) {
					const objLoc = md.object.location;
					const sg = sgQueryAtPosition(ctx, objLoc.line, objLoc.column);
					if (sg != null) {
						receiverType = sg.symType;
					}
				}
			}
		}
	}

	// ObjectField handled early (before caches) — see above

	const prebuilt = _prebuiltCache.has(pos.uri) ? _prebuiltCache.get(pos.uri) : null;
	const scopeCandidates = reuseScope ? cache.scopeCandidates
		: kind == SgCompletionKind.Identifier && prebuilt != null && completionSnapshotCurrent(prebuilt.snapshot, db, path)
			? prebuilt.candidates
			: sgGetCompletionCandidates(ctx, kind, "", receiverType, staticOwner);
	let candidates = sgFilterUnprefixedCandidates(scopeCandidates, prefix);
	if (kind == SgCompletionKind.Identifier || kind == SgCompletionKind.TypeAnnotation) {
		const locals = sgCompleteLocals(ctx, program, pos.line, pos.col + 1, prefix, kind == SgCompletionKind.TypeAnnotation);
		const shadowed: HashSet<string> = new HashSet<string>();
		for (const local of locals) shadowed.add(local.name);
		for (const c of candidates) if (!shadowed.has(c.name)) locals.push(c);
		candidates = locals;
	}

	const cachedItems = formatCompletionItemsArray(candidates, db, path);

	// Cross-module auto-import candidates
	if (offersImports) {
		const inScopeSet: HashSet<string> = new HashSet<string>();
		for (let ci = 0; ci < candidates.length; ci = ci + 1) {
			inScopeSet.add(candidates[ci].name);
		}
		const autoImportItems = lspCrossModuleCandidates(db, prefix, path, program, kind, inScopeSet, sources);
		for (let ai = 0; ai < autoImportItems.length; ai = ai + 1) {
			cachedItems.push(autoImportItems[ai]);
		}
	}

	if (kind == SgCompletionKind.Identifier || kind == SgCompletionKind.TypeAnnotation) {
		for (const kwItem of lspKeywordItems(kind, prefix)) {
			cachedItems.push(kwItem);
		}
	}

	fillCompletionCache(cache, snapshot, pos, kind as int32, prefix, cachedItems, scopeCandidates);

	return lspResponse(id, joinJsonItems(cachedItems));
}

// completionItem/resolve: the documentation of a name in scope; the type and the import edit
// of an auto-import, computed against the file as it is now.
export function handleCompletionResolve(id: string, params: JsonValue, db: TransAmDb): string {
	const decoded = lspDecodeParams<LspCompletionItemData>(params);
	if (!decoded.ok) return lspInvalidParams(id, "completionItem/resolve", decoded.error);
	const item = stringify(params);
	const data = decoded.value.data;
	if (data == null || data == "") return lspResponse(id, item);
	const fields = data.split("\t");
	const kind = fields[0];
	let added = "";
	if (kind == RESOLVE_SCOPE && fields.length == 7) {
		const doc = lspCompletionDoc(db, fields[1], fields[2], parseInt(fields[3]) as int32, fields[4], fields[5], fields[6] == "1");
		if (doc.length > 0) added = ",\"documentation\":{\"kind\":\"markdown\",\"value\":" + lspJsonString(doc) + "}";
	} else if ((kind == RESOLVE_MODULE || kind == RESOLVE_PRELUDE) && fields.length == 5) {
		const path = fields[1];
		const exportModule = fields[2];
		const name = fields[3];
		const importSpec = fields[4];
		const sym = kind == RESOLVE_PRELUDE ? lspPreludeExport(db, exportModule, name) : lspModuleExport(db, exportModule, name);
		if (sym != null) added = ",\"detail\":" + lspJsonString(sgTypeToString(sym.symbolType) + " (from " + importSpec + ")");
		const program = dbParse(db, path);
		if (program != null) {
			const source = dbGetSource(db, path);
			const lines = LineIndex.build(source);
			const clientLines = LineIndex.buildLsp(source);
			const edit = sgComputeImportEdit(program, source, name, importSpec);
			const from = lspPositionIn(lines, clientLines, source, edit.line + 1, edit.col + 1);
			const to = lspPositionIn(lines, clientLines, source, edit.line + 1, edit.endCol + 1);
			added = added + ",\"additionalTextEdits\":[" + lspFmtMultiLineTextEdit(from.line, from.character, to.line, to.character, edit.newText) + "]";
		}
	} else {
		throw new Error(`internal: completionItem/resolve got data this server never lists: ${data}`);
	}
	return lspResponse(id, item.slice(0, item.length - 1) + added + "}");
}

function lspModuleExport(db: TransAmDb, modulePath: string, name: string): Symbol | null {
	dbTypeCheck(db, modulePath);
	const exports = findModuleExports(db.exportRegistry, modulePath);
	if (exports == null) return null;
	for (const exported of exports.symbols) {
		if (exported.name == name && exported.ext == null) return exported.sym;
	}
	return null;
}

function lspPreludeExport(db: TransAmDb, modulePath: string, name: string): Symbol | null {
	const prelude = db.preludeCtx;
	if (prelude == null || prelude.table == null) return null;
	const sym = lookupLocal(prelude.table, name);
	return sym != null && sym.modulePath == modulePath ? sym : null;
}

// TypeScript-style sortText: lower number = higher priority
function lspCompletionSortText(item: SgSuggest): string {
	if (item.sortText != "") return item.sortText;
	if (item.contextFit) return "10";
	if (item.scopeDepth == 0) return "11";
	if (item.scopeDepth <= 2) return "12";
	return "15";
}

// Commit characters by symbol kind (TypeScript pattern)
function lspCommitCharsForKind(kind: SymbolKind): string {
	return match (kind) {
		SymbolKind.Function | SymbolKind.Method => "(.",
		SymbolKind.Property => ".,",
		SymbolKind.Variable | SymbolKind.Parameter => ".,;",
		_ => "",
	};
}

function lspCompletionDoc(db: TransAmDb, path: string, declaredIn: string, line: int32, name: string, containerName: string, builtin: boolean): string {
	if (declaredIn != path) lspEnsureFileLoaded(db, declaredIn);
	const doc = sgExtractDocComment(dbGetSource(db, declaredIn), line);
	if (doc == "" && builtin) return sgBuiltinDoc(name, containerName);
	return doc;
}

// Format each candidate as an individual JSON item string for caching; its documentation
// waits for completionItem/resolve.
function formatCompletionItemsArray(candidates: SgSuggest[], db: TransAmDb, path: string): string[] {
	const result: string[] = [];
	for (const item of candidates) {
		const declaredIn = item.modulePath != null && item.modulePath != "" ? item.modulePath : path;
		const data = [RESOLVE_SCOPE, path, declaredIn, String(item.location.line), item.name, item.containerName, lspHasBuiltinDoc(db, item.sym) ? "1" : "0"].join("\t");
		result.push(lspFmtCompletionItem(item.name, lspCompletionItemKind(item.kind, item.isMutable), sgTypeToString(item.symType), lspCompletionSortText(item), false, lspCommitCharsForKind(item.kind), "", "", data));
	}
	return result;
}

// A JSX candidate's location is its declaring type's; the doc sits on that type's field line.
function formatJsxCompletionItems(candidates: SgSuggest[], db: TransAmDb, path: string, program: Node): string[] {
	const result: string[] = [];
	for (const item of candidates) {
		const external = item.modulePath != "" && item.modulePath != path;
		if (external) lspEnsureFileLoaded(db, item.modulePath);
		const declared = external ? dbParse(db, item.modulePath) : program;
		let doc = "";
		if (declared != null && item.location.line > 0) {
			doc = sgExtractDocComment(dbGetSource(db, external ? item.modulePath : path), sgFieldDeclLine(declared, item.location, item.name));
		}
		result.push(lspFmtCompletionItem(item.name, lspCompletionItemKind(item.kind, false), sgTypeToString(item.symType), lspCompletionSortText(item), false, "", doc, ""));
	}
	return result;
}

// ===== Import Path Completion =====
// Scans filesystem for matching modules.

function lspCompleteImportPath(source: string, pos: LspCursorParams, db: TransAmDb, filePath: string): string[] {
	const partial = sgExtractImportPath(source, pos.line, pos.col + 1);
	// Split partial into directory prefix and filename prefix
	// "std/co" -> dir="std", filePrefix="co"
	// "std/core/" -> dir="std/core", filePrefix=""
	// "./pa" -> dir=".", filePrefix="pa"
	// "" -> dir="", filePrefix=""
	let dirPart = "";
	let filePrefix = partial;
	let lastSlash = -1;
	let si = 0;
	while (si < partial.length) {
		if (partial.charAt(si) == "/") {
			lastSlash = si;
		}
		si = si + 1;
	}
	if (lastSlash >= 0) {
		dirPart = partial.slice(0, lastSlash);
		filePrefix = partial.slice(lastSlash + 1, partial.length);
	}

	// Resolve the scan directory based on import category
	let scanDir = "";
	let insertPrefix = "";
	if (dirPart == "." || dirPart == ".." || partial.startsWith("./") || partial.startsWith("../")) {
		// Relative import — resolve against current file's directory
		const fileDir = dirname(filePath);
		if (dirPart == "") {
			scanDir = fileDir;
		} else {
			scanDir = fileDir + "/" + dirPart;
		}
		insertPrefix = "";
	} else if (dirPart.startsWith("std") || partial.startsWith("std")) {
		// std/ import — resolve against db.stdPath
		if (db.stdPath.length == 0) return [];
		if (dirPart == "") {
			scanDir = db.stdPath;
		} else {
			// "std/core" -> stdPath + "/core"
			const stdSuffix = dirPart.slice(3, dirPart.length); // strip "std"
			scanDir = db.stdPath + stdSuffix;
		}
		insertPrefix = "";
	} else if (dirPart == "" && filePrefix == "") {
		// Empty — only suggest std/ (user types ./ or ../ explicitly for relative)
		const items: string[] = [];
		items.push(lspFmtCompletionItem("std/", 19, "Standard library", "00", false, "/", "", ""));
		return items;
	} else {
		// Bare import with partial dir — try relative first
		const fileDir = dirname(filePath);
		if (dirPart == "") {
			scanDir = fileDir;
		} else {
			scanDir = fileDir + "/" + dirPart;
		}
		insertPrefix = "";
	}

	if (scanDir == "") return [];

	// Scan directory — only show MetaScript files and directories containing MS modules
	const entries = readDir(scanDir);
	const items: string[] = [];
	let idx = 0;
	for (let i = 0; i < entries.length; i = i + 1) {
		const entry = entries[i];
		const isDir = entry.charAt(entry.length - 1) == "/";
		const name = isDir ? entry.slice(0, entry.length - 1) : entry;

		// Skip hidden files/dirs
		if (name.charAt(0) == ".") continue;
		if (name == "node_modules" || name == "out" || name == "build") continue;

		// Prefix filter
		if (filePrefix.length > 0 && !lspStartsWith(name, filePrefix)) continue;

		if (isDir) {
			// Only show directories that contain MetaScript modules
			if (!lspDirHasMsEntries(scanDir + "/" + name)) continue;
			const sortIdx = idx < 10 ? "0" + idx.toString() : idx.toString();
			items.push(lspFmtCompletionItem(insertPrefix + name, 19, "module", sortIdx, false, "/", "", ""));
			idx = idx + 1;
		} else {
			// Only show .ms/.cms/.jms files (strip extension)
			const moduleName = stripMsModuleExtension(name);
			if (moduleName == "") continue;
			if (moduleName == "index") continue; // accessed via directory name
			const sortIdx = idx < 10 ? "0" + idx.toString() : idx.toString();
			items.push(lspFmtCompletionItem(insertPrefix + moduleName, 17, "module", sortIdx, false, "", "", ""));
			idx = idx + 1;
		}
	}
	return items;
}

// ImportName: suggest exported symbols from the resolved module.
// AST-based: reads ImportDeclData.importSource and importNames directly.
function lspCompleteImportName(program: Node, source: string, pos: LspCursorParams, db: TransAmDb, filePath: string): string[] {
	// AST-based: get import source from ImportDecl node
	const importSpec = sgExtractImportSource(program, pos.line);
	if (importSpec == "") return [];

	const targetPath = dbResolveImport(db, filePath, importSpec);
	if (targetPath == "") return [];

	// Ensure the target module is loaded and its exports are registered
	lspEnsureFileLoaded(db, targetPath);
	if (findModuleExports(db.exportRegistry, targetPath) == null) {
		// Target not yet in registry — register its exports directly
		dbEnsureModuleExports(db, targetPath);
	}

	const modExports = findModuleExports(db.exportRegistry, targetPath);
	if (modExports == null) return [];

	// Prefix: reuse sgGetPrefix (same as any identifier completion)
	const namePrefix = sgGetPrefix(source, pos.line, pos.col);
	// AST-based: get already-imported names from ImportDeclData.importNames
	const existingNames = sgExtractExistingImportNames(program, pos.line, pos.col + 1);

	const items: string[] = [];
	let idx = 0;
	for (let i = 0; i < modExports.symbols.length; i = i + 1) {
		const sym = modExports.symbols[i];
		// Skip extension methods (they're auto-imported, not named imports)
		if (sym.ext != null) continue;
		// Skip already-imported names
		let alreadyImported = false;
		for (let j = 0; j < existingNames.length; j = j + 1) {
			if (existingNames[j] == sym.name) { alreadyImported = true; j = existingNames.length; }
		}
		if (alreadyImported) continue;
		// Prefix filter
		if (namePrefix.length > 0 && !lspStartsWith(sym.name, namePrefix)) continue;
		const kindNum = lspCompletionItemKind(sym.sym.symbolKind, false);
		const detail = sgTypeToString(sym.sym.symbolType);
		const sortIdx = idx < 10 ? "0" + idx.toString() : idx.toString();
		items.push(lspFmtCompletionItem(sym.name, kindNum, detail, sortIdx, false, "", "", ""));
		idx = idx + 1;
	}
	return items;
}

// Check if a directory contains at least one MetaScript file.
function lspDirHasMsEntries(dirPath: string): boolean {
	const entries = readDir(dirPath);
	for (let i = 0; i < entries.length; i = i + 1) {
		const entry = entries[i];
		if (entry.charAt(entry.length - 1) == "/") continue; // skip subdirs
		if (isMsModuleExtension(entry)) return true;
	}
	return false;
}

function lspStartsWith(text: string, prefix: string): boolean {
	if (prefix.length > text.length) return false;
	let i = 0;
	while (i < prefix.length) {
		if (text.charAt(i) != prefix.charAt(i)) return false;
		i = i + 1;
	}
	return true;
}

// Join pre-formatted JSON items into a response array.
function joinJsonItems(items: string[]): string {
	if (items.length == 0) return "[]";
	return "[" + items.join(",") + "]";
}

// Filter cached completion items by prefix match on label.
// ===== Object-field completion: the contextual type, not the declaration =====
// Completion used to resolve an object literal's type by climbing to an
// annotated VariableDecl, so it only fired for `const x: T = { … }`. The
// checker now records each literal's contextual type at its own '{', and the
// innermost literal is resolved from that — argument, return and nested
// positions all complete. Measured before the fix: only DECLS_FIXTURE case A hit.

const COMPLETION_FIXTURE = `interface Style { colorX: string; widthX: number; padX: number; }
interface VNode { tagX: string; }
function mk(s: Style): VNode { return { tagX: "d" }; }
interface Sheet { btn: Style; }
`;

function completionFixtureAt(tail: string, line: int32, col: int32): string {
	const db = createTransAmDb();
	dbSetFileText(db, lspUriToPath("file:///objcomp.ms"), `${COMPLETION_FIXTURE}${tail}`);
	const params = `{"textDocument":{"uri":"file:///objcomp.ms"},"position":{"line":${line},"character":${col}}}`;
	return handleCompletion("1", lspJsonOf(params), db, createCompletionCache());
}

test "object completion: annotated variable" {
	const r = completionFixtureAt("const a: Style = {  };\n", 4, 18);
	assert r.indexOf("colorX", 0) >= 0;
}

test "object completion: nested literal offers the INNER type" {
	const r = completionFixtureAt("const c: Sheet = { btn: {  } };\n", 4, 25);
	assert r.indexOf("colorX", 0) >= 0;
	assert r.indexOf("\"label\":\"btn\"", 0) < 0;
}

test "object completion: function argument" {
	const r = completionFixtureAt("const b = mk({  });\n", 4, 14);
	assert r.indexOf("colorX", 0) >= 0;
}

test "object completion: argument with no enclosing variable" {
	const r = completionFixtureAt("function run(): void { mk({  }); }\n", 4, 27);
	assert r.indexOf("colorX", 0) >= 0;
}

test "object completion: a satisfies operand offers the checked type" {
	const r = completionFixtureAt("const s = {  } satisfies Style;\n", 4, 11);
	assert r.indexOf("colorX", 0) >= 0, r;
}

test "object completion: return position" {
	const r = completionFixtureAt("function give(): Style { return {  }; }\n", 4, 33);
	assert r.indexOf("colorX", 0) >= 0;
}

// Cross-module macro-arg completion — the Neon createStyles shape. The macro
// rewrites each entry to styleOfX(entry); its body references Node/NodeKind
// imported by the DECLARING module, so the engine compile needs that module's
// ctx registered (lookupModuleCtx) — batch registers it in checkProgram, the
// db must full-check macro-declaring deps on demand.

const MACRO_MOD_FIXTURE = `import { Node, NodeKind } from "std/meta";
export interface StyleX { colorX: string; widthX: number; }
export function styleOfX(s: StyleX): StyleX { return s; }
export macro sheetX(node: Node): Node {
	let entries: Node[] = [];
	for (const v of node.properties) {
		entries.push({
			kind: NodeKind.CallExpr, line: v.line, column: v.column,
			callee: { kind: NodeKind.Identifier, line: v.line, column: v.column, name: "styleOfX" },
			arguments: [v],
		});
	}
	return {
		kind: NodeKind.ObjectLiteral, line: node.line, column: node.column,
		properties: entries, keys: node.keys, keyLocations: node.keyLocations,
	};
}
`;

const MACRO_USE_FIXTURE = `import { sheetX, styleOfX } from "./macmod";

const s = sheetX({ box: {  } });
`;

function macroFixtureDb(): TransAmDb {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, lspUriToPath("file:///macmod.ms"), MACRO_MOD_FIXTURE);
	dbSetFileText(db, lspUriToPath("file:///macuse.ms"), MACRO_USE_FIXTURE);
	dbEnsureModuleExports(db, lspUriToPath("file:///macmod.ms"));
	return db;
}

test "cross-module macro body compiles in LSP db" {
	const db = macroFixtureDb();
	const ctx = dbTypeCheck(db, lspUriToPath("file:///macuse.ms"));
	assert ctx != null;
	let bad = false;
	for (const e of ctx.errors) {
		if (e.message.indexOf("evaluator unavailable", 0) >= 0) bad = true;
		if (e.message.indexOf("Unresolved type", 0) >= 0) bad = true;
	}
	assert !bad;
}

test "object completion: macro argument literal (Neon createStyles shape)" {
	const db = macroFixtureDb();
	const params = `{"textDocument":{"uri":"file:///macuse.ms"},"position":{"line":2,"character":25}}`;
	const r = handleCompletion("1", lspJsonOf(params), db, createCompletionCache());
	assert r.indexOf("colorX", 0) >= 0;
}

// JSX shape (Neon element macro): the style attr literal is re-emitted as a call
// argument by the macro; its position must survive and complete against the
// param type. Callee stamped at the TAG position (no literal-position collision).

const JSX_MACRO_FIXTURE = `import { Node, NodeKind } from "std/meta";
export interface StyleX { colorX: string; widthX: number; }
export function styleOfX(s: StyleX): StyleX { return s; }
export macro jelX(node: Node): Node {
	let args: Node[] = [];
	for (const a of node.jsxAttrs) {
		if (a.jsxAttrName === "style") {
			args.push(a.jsxAttrValue);
		}
	}
	return {
		kind: NodeKind.CallExpr, line: node.line, column: node.column,
		callee: { kind: NodeKind.Identifier, line: node.line, column: node.column, name: "styleOfX" },
		arguments: args,
	};
}
`;

const JSX_USE_FIXTURE = `import { jelX, styleOfX } from "./jelmod";

const t = jelX(<div style={{  }}></div>);
`;

test "object completion: JSX style attribute literal (Neon element shape)" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, lspUriToPath("file:///jelmod.ms"), JSX_MACRO_FIXTURE);
	dbSetFileText(db, lspUriToPath("file:///jeluse.ms"), JSX_USE_FIXTURE);
	dbEnsureModuleExports(db, lspUriToPath("file:///jelmod.ms"));
	const params = `{"textDocument":{"uri":"file:///jeluse.ms"},"position":{"line":2,"character":28}}`;
	const r = handleCompletion("1", lspJsonOf(params), db, createCompletionCache());
	assert r.indexOf("colorX", 0) >= 0;
}

// Lifecycle parity matters: didOpen records the user file's import edges, and
// didChange's invalidation reaches dependents THROUGH those edges. Raw
// dbSetFileText without a prior didOpen leaves the dependent green and stale.
test "object completion: macro module edit refreshes the expansion" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	handleDidOpen(lspJsonOf(`{"textDocument":{"uri":"file:///macmod.ms","text":${lspJsonString(MACRO_MOD_FIXTURE)}}}`), db);
	handleDidOpen(lspJsonOf(`{"textDocument":{"uri":"file:///macuse.ms","text":${lspJsonString(MACRO_USE_FIXTURE)}}}`), db);
	const params = `{"textDocument":{"uri":"file:///macuse.ms"},"position":{"line":2,"character":25}}`;
	const r1 = handleCompletion("1", lspJsonOf(params), db, createCompletionCache());
	assert r1.indexOf("colorX", 0) >= 0;
	assert r1.indexOf("padX", 0) < 0;
	const v2 = MACRO_MOD_FIXTURE.replace("colorX: string;", "colorX: string; padX: number;");
	handleDidChange(lspJsonOf(`{"textDocument":{"uri":"file:///macmod.ms"},"contentChanges":[{"text":${lspJsonString(v2)}}]}`), db);
	const r2 = handleCompletion("2", lspJsonOf(params), db, createCompletionCache());
	assert r2.indexOf("padX", 0) >= 0;
}

test "mutually importing macro modules terminate" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	const cycA = `import { mB } from "./cycb";
import { Node } from "std/meta";
export macro mA(node: Node): Node { return node; }
`;
	const cycB = `import { mA } from "./cyca";
import { Node } from "std/meta";
export macro mB(node: Node): Node { return node; }
`;
	dbSetFileText(db, lspUriToPath("file:///cyca.ms"), cycA);
	dbSetFileText(db, lspUriToPath("file:///cycb.ms"), cycB);
	dbEnsureModuleExports(db, lspUriToPath("file:///cyca.ms"));
	dbEnsureModuleExports(db, lspUriToPath("file:///cycb.ms"));
	const use = `import { mA } from "./cyca";

const z = mA({ a: 1 });
`;
	dbSetFileText(db, lspUriToPath("file:///cycuse.ms"), use);
	const ctx = dbTypeCheck(db, lspUriToPath("file:///cycuse.ms"));
	assert ctx != null;
}

// ===== Keyword completion =====

test "keyword completion: statement prefix offers converter" {
	const r = completionFixtureAt("conv\n", 4, 4);
	assert r.indexOf("\"label\":\"converter\"", 0) >= 0;
}

test "keyword completion: statement prefix offers function" {
	const r = completionFixtureAt("fun\n", 4, 3);
	assert r.indexOf("\"label\":\"function\"", 0) >= 0;
}

test "keyword completion: type annotation offers uint32 not function" {
	const r = completionFixtureAt("const v: uin = 0;\n", 4, 12);
	assert r.indexOf("\"label\":\"uint32\"", 0) >= 0;
	assert r.indexOf("\"label\":\"function\"", 0) < 0;
}

test "keyword completion: member access offers no keywords" {
	const r = completionFixtureAt("function f(s: Style): void { s. }\n", 4, 31);
	assert r.indexOf("colorX", 0) >= 0;
	assert r.indexOf("\"label\":\"const\"", 0) < 0;
}

test "keyword completion: annotation on decl without initializer" {
	const r = completionFixtureAt("let v: uin\n", 4, 10);
	assert r.indexOf("\"label\":\"uint32\"", 0) >= 0;
}

test "keyword completion: file holds a decl without initializer elsewhere" {
	const r = completionFixtureAt("conv\nlet v: uin\n", 4, 4);
	assert r.indexOf("\"label\":\"converter\"", 0) >= 0;
}

test "keyword completion: items carry the LSP Keyword kind" {
	const r = completionFixtureAt("conv\n", 4, 4);
	assert r.indexOf("\"label\":\"converter\",\"kind\":14", 0) >= 0;
}

test "keyword completion: a clean file still offers keywords" {
	const r = completionFixtureAt("const q = 1;\nfun\n", 5, 3);
	assert r.indexOf("\"label\":\"function\"", 0) >= 0;
}

test "keyword completion: object field context offers none" {
	const r = completionFixtureAt("const a: Style = {  };\n", 4, 18);
	assert r.indexOf("colorX", 0) >= 0;
	assert r.indexOf("\"kind\":14", 0) < 0;
}

test "keyword completion: import name context offers none" {
	const r = completionFixtureAt("import { m } from \"./x\";\n", 4, 10);
	assert r.indexOf("\"kind\":14", 0) < 0;
}

test "keyword completion: a prefix matching no keyword adds no noise" {
	const r = completionFixtureAt("zzq\n", 4, 3);
	assert r.indexOf("\"kind\":14", 0) < 0;
}

test "keyword completion: parameter annotation offers type keywords" {
	const r = completionFixtureAt("function g(p: uin): void { }\n", 4, 17);
	assert r.indexOf("\"label\":\"uint32\"", 0) >= 0;
}

test "keyword completion: prebuilt empty-prefix includes const" {
	const db = createTransAmDb();
	dbSetFileText(db, lspUriToPath("file:///kwpre.ms"), "const a = 1;\n\n");
	prebuildCompletionCache(db, lspUriToPath("file:///kwpre.ms"), "file:///kwpre.ms");
	const params = `{"textDocument":{"uri":"file:///kwpre.ms"},"position":{"line":1,"character":0}}`;
	const r = handleCompletion("1", lspJsonOf(params), db, createCompletionCache());
	assert r.indexOf("\"label\":\"const\"", 0) >= 0;
}

export function completionDataOf(response: string, label: string): string[] {
	const data: string[] = [];
	for (const item of lspJsonItems(lspJsonOf(response).result)) {
		if (item.label.asString() == label) data.push(item.data.asString());
	}
	return data;
}

// completionItem/resolve of the listed item labelled `label` in a completion response.
function resolveListed(db: TransAmDb, response: string, label: string): string {
	const listed = completionDataOf(response, label);
	if (listed.length == 0) return "no item " + label;
	const data = listed[0];
	return handleCompletionResolve("9", lspJsonOf(`{"label":${lspJsonString(label)},"data":${lspJsonString(data)}}`), db);
}

test "completion resolve: same-named exports of two modules keep their own import edit" {
	const db = createTransAmDb();
	dbSetFileText(db, "/twin/a.ms", "export function twinShared(): int32 { return 1; }\n");
	dbSetFileText(db, "/twin/b.ms", "export function twinShared(): string { return \"b\"; }\n");
	dbSetFileText(db, "/twin/main.ms", "import { } from \"./a\";\nimport { } from \"./b\";\ntwin");
	recordFixtureImports(db, "/twin/main.ms");
	const r = handleCompletion("1", lspJsonOf(cacheProbeParams("file:///twin/main.ms", 2, 4)), db, createCompletionCache());
	const listed = completionDataOf(r, "twinShared");
	assert listed.length == 2, r;
	const resolved = listed.map((data: string): string =>
		handleCompletionResolve("2", lspJsonOf(`{"label":"twinShared","data":${lspJsonString(data)}}`), db));
	const fromA = resolved.find((x: string): boolean => x.indexOf("(from ./a)", 0) >= 0);
	const fromB = resolved.find((x: string): boolean => x.indexOf("(from ./b)", 0) >= 0);
	assert fromA != null && fromA.indexOf("\"detail\":\"() => int32 (from ./a)\"", 0) >= 0, resolved.join("\n");
	assert fromB != null && fromB.indexOf("\"detail\":\"() => string (from ./b)\"", 0) >= 0, resolved.join("\n");
	assert fromA.indexOf("\"start\":{\"line\":0,", 0) >= 0 && fromB.indexOf("\"start\":{\"line\":1,", 0) >= 0, resolved.join("\n");
}

test "completion resolve: a listed auto-import resolves its import edit against the file as edited after the list" {
	const db = sourcesDb("/resolveedited");
	const listed = sourcesComplete(db, createCompletionCache(), "/resolveedited");
	const before = resolveListed(db, listed, "alpLib");
	assert before.indexOf("\"detail\":\"() => int32 (from ./lib)\"", 0) >= 0, before;
	assert before.indexOf("\"newText\":\", alpLib\"", 0) >= 0, before;
	handleDidChange(lspJsonOf(`{"textDocument":{"uri":"file:///resolveedited/main.ms","version":2},"contentChanges":[{"text":${lspJsonString("// moved\n" + SOURCES_MAIN + "L")}}]}`), db);
	const after = resolveListed(db, listed, "alpLib");
	assert after.indexOf("\"detail\":\"() => int32 (from ./lib)\"", 0) >= 0, after;
	assert after.indexOf("\"start\":{\"line\":1,", 0) >= 0 && after.indexOf("\"newText\":\", alpLib\"", 0) >= 0, after;
}

test "completion resolve: an item without data is returned as sent, and data this server never lists fails loud" {
	const db = createTransAmDb();
	assert handleCompletionResolve("1", lspJsonOf(`{"label":"alpLib"}`), db) == lspResponse("1", `{"label":"alpLib"}`);
	let refused = "";
	try {
		handleCompletionResolve("2", lspJsonOf(`{"label":"alpLib","data":"7:12"}`), db);
	} catch (e) {
		refused = "" + e;
	}
	assert refused.indexOf("internal: completionItem/resolve got data this server never lists: 7:12", 0) >= 0, refused;
}

test "completion resolve: a name in scope lists no documentation and resolves its doc comment" {
	const db = createTransAmDb();
	dbSetFileText(db, "/resolvedoc/main.ms", "/** Counts the docs. */\nconst docCount = 1;\ndocC");
	const r = handleCompletion("1", lspJsonOf(cacheProbeParams("file:///resolvedoc/main.ms", 2, 4)), db, createCompletionCache());
	assert r.indexOf("\"label\":\"docCount\"", 0) >= 0 && r.indexOf("documentation", 0) < 0, r;
	assert resolveListed(db, r, "docCount").indexOf("Counts the docs.", 0) >= 0;
}

function cacheProbeParams(uri: string, line: int32, col: int32): string {
	return `{"textDocument":{"uri":"${uri}"},"position":{"line":${line},"character":${col}}}`;
}

test "completion cache: an input edit that keeps the line and prefix drops the cached list" {
	const uri = "file:///cachedit.ms";
	const path = lspUriToPath(uri);
	const db = createTransAmDb();
	const cache = createCompletionCache();
	dbSetFileText(db, path, "const alpone = 1;\nconst alptwo = 2;\nalp");
	const first = handleCompletion("1", lspJsonOf(cacheProbeParams(uri, 2, 3)), db, cache);
	assert first.indexOf("\"label\":\"alpone\"", 0) >= 0;
	dbSetFileText(db, path, "const alpone = 1;\nconst alpnew = 2;\nalp");
	const second = handleCompletion("2", lspJsonOf(cacheProbeParams(uri, 2, 3)), db, cache);
	assert second.indexOf("\"label\":\"alpnew\"", 0) >= 0;
	assert second.indexOf("\"label\":\"alptwo\"", 0) < 0;
}

test "completion cache: an extended prefix reuses unprefixed scope candidates" {
	const uri = "file:///cachereuse.ms";
	const path = lspUriToPath(uri);
	const db = createTransAmDb();
	const cache = createCompletionCache();
	dbSetFileText(db, path, "const alpone = 1;\nconst betone = 2;\nal");
	handleCompletion("1", lspJsonOf(cacheProbeParams(uri, 2, 1)), db, cache);
	handleCompletion("2", lspJsonOf(cacheProbeParams(uri, 2, 1)), db, cache);
	assert cache.snapshot != null;
	const firstCandidate = cache.scopeCandidates[0];
	assert cache.prefix == "a";
	const narrowed = handleCompletion("3", lspJsonOf(cacheProbeParams(uri, 2, 2)), db, cache);
	assert cache.scopeCandidates[0] == firstCandidate;
	assert cache.prefix == "al";
	assert narrowed.indexOf("\"label\":\"alpone\"", 0) >= 0;
	assert narrowed.indexOf("\"label\":\"betone\"", 0) < 0;
}

test "completion cache: stable prefixes keep case and substring matches" {
	for (const prefix of ["fo", "oo"]) {
		const uri = "file:///cachefuzzy.ms";
		const path = lspUriToPath(uri);
		const db = createTransAmDb();
		const cache = createCompletionCache();
		dbSetFileText(db, path, "const Foobar = 1;\n" + prefix + "\n");
		handleCompletion("0", lspJsonOf(cacheProbeParams(uri, 1, 1)), db, cache);
		handleCompletion("0", lspJsonOf(cacheProbeParams(uri, 1, 1)), db, cache);
		assert cache.snapshot != null;
		const cached = handleCompletion("1", lspJsonOf(cacheProbeParams(uri, 1, 2)), db, cache);
		const direct = handleCompletion("1", lspJsonOf(cacheProbeParams(uri, 1, 2)), db, createCompletionCache());
		assert direct.indexOf("\"label\":\"Foobar\"", 0) >= 0;
		assert cached == direct;
	}
}

test "completion cache: filtering unprefixed candidates preserves checker ranking without mutating them" {
	const db = createTransAmDb();
	const path = "/cacherank.ms";
	dbSetFileText(db, path, "const xazz = 1;\nconst aaaz = 2;\nconst Foobar = 3;\n");
	const ctx = dbTypeCheck(db, path);
	assert ctx != null;
	const all = sgGetCompletionCandidates(ctx, SgCompletionKind.Identifier, "", null);
	for (const prefix of ["a", "az", "fo", "oo"]) {
		const filtered = sgFilterUnprefixedCandidates(all, prefix);
		const direct = sgGetCompletionCandidates(ctx, SgCompletionKind.Identifier, prefix, null);
		assert filtered.length == direct.length;
		for (let i: int32 = 0; i < direct.length; i++) {
			assert filtered[i].sym == direct[i].sym;
			assert filtered[i].prefixScore == direct[i].prefixScore;
		}
	}
	for (const candidate of all) assert candidate.prefixScore == 2;
}

test "completion cache: another db never reuses the list of the first" {
	const uri = "file:///cachedbs.ms";
	const path = lspUriToPath(uri);
	const first = createTransAmDb();
	const second = createTransAmDb();
	const cache = createCompletionCache();
	dbSetFileText(first, path, "const alpone = 1;\nal");
	dbSetFileText(second, path, "const alpzzz = 1;\nal");
	handleCompletion("1", lspJsonOf(cacheProbeParams(uri, 1, 2)), first, cache);
	const fromSecond = handleCompletion("2", lspJsonOf(cacheProbeParams(uri, 1, 2)), second, cache);
	assert fromSecond.indexOf("\"label\":\"alpzzz\"", 0) >= 0;
	assert fromSecond.indexOf("\"label\":\"alpone\"", 0) < 0;
}

test "completion cache: a prebuilt list built before an edit is not served after it" {
	const uri = "file:///prebuiltedit.ms";
	const path = lspUriToPath(uri);
	const db = createTransAmDb();
	dbSetFileText(db, path, "const oldname = 1;\n\n");
	prebuildCompletionCache(db, path, uri);
	dbSetFileText(db, path, "const newname = 1;\n\n");
	const r = handleCompletion("1", lspJsonOf(cacheProbeParams(uri, 1, 0)), db, createCompletionCache());
	assert r.indexOf("\"label\":\"newname\"", 0) >= 0;
	assert r.indexOf("\"label\":\"oldname\"", 0) < 0;
}

test "completion cache: a prebuilt list built before a dependency edit is not current after it" {
	const uri = "file:///prebuiltdepuse.ms";
	const path = lspUriToPath(uri);
	const depPath = lspUriToPath("file:///prebuiltdep.ms");
	const db = createTransAmDb();
	dbSetFileText(db, depPath, "export const depold = 1;\n");
	dbSetFileText(db, path, 'import { depold } from "./prebuiltdep";\nconst x = depold;\n\n');
	prebuildCompletionCache(db, path, uri);
	const before = _prebuiltCache.get(uri);
	assert before != null && completionSnapshotCurrent(before.snapshot, db, path);
	dbSetFileText(db, depPath, "export const depnew = 1;\n");
	const after = _prebuiltCache.get(uri);
	assert after != null && !completionSnapshotCurrent(after.snapshot, db, path);
}

test "completion cache: closing a document drops its prebuilt list" {
	const uri = "file:///prebuiltclose.ms";
	const db = createTransAmDb();
	handleDidOpen(lspJsonOf(`{"textDocument":{"uri":"${uri}","text":"const closename = 1;\\n"}}`), db);
	assert _prebuiltCache.has(uri);
	handleDidClose(lspJsonOf(`{"textDocument":{"uri":"${uri}"}}`), db);
	assert !_prebuiltCache.has(uri);
}

test "completion cache: a prebuilt list of an unchanged snapshot is served" {
	const uri = "file:///prebuiltkeep.ms";
	const path = lspUriToPath(uri);
	const db = createTransAmDb();
	const cache = createCompletionCache();
	dbSetFileText(db, path, "const keepname = 1;\n\n");
	handleCompletion("0", lspJsonOf(cacheProbeParams(uri, 1, 0)), db, cache);
	prebuildCompletionCache(db, path, uri);
	const r = handleCompletion("1", lspJsonOf(cacheProbeParams(uri, 1, 0)), db, cache);
	assert r.indexOf("\"label\":\"keepname\"", 0) >= 0;
	assert cache.snapshot != null;
	assert cache.prefix == "";
}

test "completion cache: a prebuilt list answers the payload an uncached completion does" {
	const uri = "file:///prebuiltsame.ms";
	const path = lspUriToPath(uri);
	const globals = ["const pinglobal = 1;"];
	for (let i: int32 = 0; i < 101; i++) {
		globals.push(`const pinextra${i} = ${i};`);
	}
	const params = cacheProbeParams(uri, globals.length + 2, 1);
	const db = createTransAmDb();
	dbSetFileText(db, path, globals.join("\n") +
		"\nfunction pinfn(pinparam: int32): void {\n\tconst pinlocal = pinparam;\n\t\n}\n");
	handleCompletion("0", lspJsonOf(params), db, createCompletionCache());
	prebuildCompletionCache(db, path, uri);
	const cache = createCompletionCache();
	const viaPrebuilt = handleCompletion("1", lspJsonOf(params), db, cache);
	assert cache.snapshot != null;
	_prebuiltCache = new HashMap<string, PrebuiltCompletion>();
	const uncached = handleCompletion("1", lspJsonOf(params), db, createCompletionCache());
	assert viaPrebuilt == uncached;
	assert viaPrebuilt.indexOf("\"label\":\"pinglobal\"", 0) >= 0;
	assert viaPrebuilt.indexOf("\"label\":\"pinlocal\"", 0) >= 0;
	assert viaPrebuilt.indexOf("\"label\":\"pinparam\"", 0) >= 0;
	const labels = viaPrebuilt.split("\"label\":").length - 1;
	assert labels > 100;
	assert viaPrebuilt.split("\"data\":").length - 1 == labels - viaPrebuilt.split("\"detail\":\"keyword\"").length + 1;
}

test "completion cache: a computation cancelled or overtaken by an input change is not stored" {
	const path = lspUriToPath("file:///cachestop.ms");
	const db = createTransAmDb();
	const cache = createCompletionCache();
	dbSetFileText(db, path, "const stopone = 1;\n");
	const ctx = dbTypeCheck(db, path);
	assert ctx != null;
	const snapshot = completionSnapshotOf(db, ctx);
	const pos: LspCursorParams = { uri: "file:///cachestop.ms", line: 1, col: 0, col1: 1 };
	requestCancel(db.cancelCtx);
	fillCompletionCache(cache, snapshot, pos, 0, "", ["{}"]);
	assert cache.snapshot == null && cache.items.length == 0;
	resetCancel(db.cancelCtx);
	fillCompletionCache(cache, snapshot, pos, 0, "", ["{}"]);
	assert cache.snapshot == null && cache.items.length == 0;
	const beforeEdit = completionSnapshotOf(db, dbTypeCheck(db, path)!);
	dbSetFileText(db, path, "const stoptwo = 1;\n");
	fillCompletionCache(cache, beforeEdit, pos, 0, "", ["{}"]);
	assert cache.snapshot == null && cache.items.length == 0;
}

const SOURCES_LIB = "export function alpOther(): int32 { return 1; }\nexport function alpLib(): int32 { return 2; }\nexport function alpInfer() { return 3; }\nexport function alpReal(): int32 { return 5; }\n";
const SOURCES_OUTSIDE = "export function alpOutside(): int32 { return 4; }\n";
const SOURCES_MAIN = "import { alpOther } from \"./lib\";\nconst alpmain = alpOther();\nalp";

function recordFixtureImports(db: TransAmDb, path: string): void {
	recordImportsForFile(db, path, dbParse(db, path));
}

function sourcesDb(dir: string): TransAmDb {
	const db = createTransAmDb();
	dbSetFileText(db, dir + "/lib.ms", SOURCES_LIB);
	dbSetFileText(db, dir + "/outside.ms", SOURCES_OUTSIDE);
	dbSetFileText(db, dir + "/main.ms", SOURCES_MAIN);
	recordFixtureImports(db, dir + "/main.ms");
	return db;
}

function sourcesComplete(db: TransAmDb, cache: CompletionCache, dir: string): string {
	return handleCompletion("1", lspJsonOf(cacheProbeParams("file://" + dir + "/main.ms", 2, 3)), db, cache);
}

test "auto-import sources: a module no import reaches stays out whatever earlier queries registered" {
	const fresh = sourcesComplete(sourcesDb("/srcpin1"), createCompletionCache(), "/srcpin1");
	assert fresh.indexOf("\"label\":\"alpLib\"", 0) >= 0;
	assert fresh.indexOf("\"label\":\"alpOutside\"", 0) < 0;
	const db = sourcesDb("/srcpin1");
	dbEnsureModuleExports(db, "/srcpin1/outside.ms");
	assert dbTypeCheck(db, "/srcpin1/outside.ms") != null;
	const cache = createCompletionCache();
	const warm = sourcesComplete(db, cache, "/srcpin1");
	assert warm.indexOf("\"label\":\"alpOutside\"", 0) < 0;
	assert warm == fresh;
	assert sourcesComplete(db, cache, "/srcpin1") == fresh;
}

test "auto-import sources: opening and closing a root with unchanged text moves the list without a new revision" {
	const db = sourcesDb("/srcpin2");
	const cache = createCompletionCache();
	const base = sourcesComplete(db, cache, "/srcpin2");
	sourcesComplete(db, cache, "/srcpin2");
	assert cache.snapshot != null && cache.scopeCandidates.length > 0;
	const scopeCandidate = cache.scopeCandidates[0];
	const revision = db.revision.value;
	markDocumentOpen("/srcpin2/outside.ms");
	const opened = sourcesComplete(db, cache, "/srcpin2");
	const sameCandidate = cache.scopeCandidates[0] == scopeCandidate;
	markDocumentClosed("/srcpin2/outside.ms");
	const closed = sourcesComplete(db, cache, "/srcpin2");
	assert db.revision.value == revision;
	assert base.indexOf("\"label\":\"alpOutside\"", 0) < 0;
	assert opened.indexOf("\"label\":\"alpOutside\"", 0) >= 0;
	assert opened.indexOf("\"labelDetails\":{\"description\":\"./outside\"}", 0) >= 0;
	assert resolveListed(db, opened, "alpOutside").indexOf("additionalTextEdits", 0) >= 0;
	assert closed == base;
	assert sameCandidate && cache.scopeCandidates[0] == scopeCandidate;
}

test "auto-import sources: an inferred return type reads the same before and after the module is checked" {
	const fresh = sourcesComplete(sourcesDb("/srcpin3"), createCompletionCache(), "/srcpin3");
	const db = sourcesDb("/srcpin3");
	assert dbTypeCheck(db, "/srcpin3/main.ms") != null;
	assert dbTypeCheck(db, "/srcpin3/lib.ms") != null;
	const warm = sourcesComplete(db, createCompletionCache(), "/srcpin3");
	assert fresh.indexOf("\"label\":\"alpInfer\"", 0) >= 0;
	assert warm == fresh;
}

test "auto-import sources: an inferred return type resolves to its checked type" {
	const db = sourcesDb("/srcpin4");
	const fresh = sourcesComplete(db, createCompletionCache(), "/srcpin4");
	assert fresh.indexOf("\"label\":\"alpInfer\",\"labelDetails\":{\"description\":\"./lib\"},\"kind\":3,\"data\":", 0) >= 0, fresh;
	assert resolveListed(db, fresh, "alpInfer").indexOf("\"detail\":\"() => int32 (from ./lib)\"", 0) >= 0;
}

test "auto-import sources: a re-export under an alias and a reachable unopened module both stay offered" {
	const db = sourcesDb("/srcpin5");
	dbSetFileText(db, "/srcpin5/barrel.ms", "export { alpReal as alpAlias } from \"./lib\";\nexport const alpZ = 1;\n");
	dbSetFileText(db, "/srcpin5/main.ms", "import { alpOther } from \"./lib\";\nimport { alpZ } from \"./barrel\";\nconst alpmain = alpOther() + alpZ;\nalp");
	recordFixtureImports(db, "/srcpin5/main.ms");
	const r = handleCompletion("1", lspJsonOf(cacheProbeParams("file:///srcpin5/main.ms", 3, 3)), db, createCompletionCache());
	assert r.indexOf("\"label\":\"alpAlias\"", 0) >= 0;
	assert r.indexOf("\"description\":\"./barrel\"", 0) >= 0;
	assert r.indexOf("\"label\":\"alpLib\"", 0) >= 0;
	assert r.indexOf("\"label\":\"alpOutside\"", 0) < 0;
}

test "auto-import sources: a std module a file imports explicitly stays offered" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, "/srcpin6/main.ms", "import { readFile } from \"std/fs\";\nconst readback = readFile;\nwriteFi");
	recordFixtureImports(db, "/srcpin6/main.ms");
	const r = handleCompletion("1", lspJsonOf(cacheProbeParams("file:///srcpin6/main.ms", 2, 7)), db, createCompletionCache());
	assert r.indexOf("\"label\":\"writeFile\"", 0) >= 0;
	assert r.indexOf("\"description\":\"std/fs\"", 0) >= 0;
}

test "auto-import sources: the configured entry roots the sources of a file the entry does not import" {
	const db = sourcesDb("/srcpin7");
	dbSetFileText(db, "/srcpin7/app.ms", "import { alpUse } from \"./use\";\nalpUse;\n");
	dbSetFileText(db, "/srcpin7/use.ms", "export const alpUse = 1;\n");
	const params = cacheProbeParams("file:///srcpin7/main.ms", 2, 3);
	const inferred = handleCompletion("1", lspJsonOf(params), db, createCompletionCache());
	const configured = handleCompletion("1", lspJsonOf(params), db, createCompletionCache(), ["/srcpin7/app.ms"]);
	assert inferred.indexOf("\"label\":\"alpUse\"", 0) < 0;
	assert configured.indexOf("\"label\":\"alpUse\"", 0) >= 0 && configured.indexOf("\"description\":\"./use\"", 0) >= 0;
	assert configured.indexOf("\"label\":\"alpLib\"", 0) >= 0;
	assert configured.indexOf("\"label\":\"alpOutside\"", 0) < 0;
}

test "auto-import sources: a module the prelude or a project global import brings is no source, a std module outside them is" {
	const db = createTransAmDb();
	dbSetStdPath(db, resolveRuntimeDir() + "/std");
	dbSetFileText(db, "/srcpin8/implicit.ms", "export const implicitOne = 1;\n");
	dbSetFileText(db, "/srcpin8/lib/explicit.ms", "export const explicitOne = 1;\n");
	assert dbSetGlobalImports(db, ["/srcpin8/implicit.ms"]).length == 0;
	dbEnsurePrelude(db);
	const fs = dbResolveImport(db, "/srcpin8/main.ms", "std/fs");
	const candidates = [dbResolveImport(db, "/srcpin8/main.ms", "std/core/string"), dbResolveImport(db, "/srcpin8/lib/explicit.ms", "std/core/system"), fs, "/srcpin8/implicit.ms", "/srcpin8/lib/explicit.ms", "/srcpin8/main.ms"];
	assert lspAutoImportSources(db, candidates, "/srcpin8/main.ms").join(",") == fs + ",/srcpin8/lib/explicit.ms";
}

function literalCompletionAt(tail: string): string {
	const at = tail.indexOf("^", 0);
	let line = 4;
	let lineStart = 0;
	for (let i = 0; i < at; i += 1) {
		if (tail.byteAt(i) == 10) {
			line += 1;
			lineStart = i + 1;
		}
	}
	return completionFixtureAt(tail.slice(0, at) + tail.slice(at + 1), line, at - lineStart);
}

function hasLabel(r: string, label: string): boolean {
	return r.indexOf(`"label":"${label}"`, 0) >= 0;
}

function labelCount(r: string): int32 {
	let n = 0;
	let from = 0;
	while (true) {
		const i = r.indexOf("\"label\":", from);
		if (i < 0) return n;
		n += 1;
		from = i + 1;
	}
}

test "string completion: typeof on a union offers its kinds before the tags" {
	const r = literalCompletionAt("function f(u: int64 | uint64 | string): boolean { return typeof u === \"^\"; }\n");
	assert labelCount(r) == 10;
	assert hasLabel(r, "int64") && hasLabel(r, "uint64") && hasLabel(r, "string") && hasLabel(r, "bigint");
	assert r.indexOf("\"label\":\"uint64\"", 0) < r.indexOf("\"label\":\"bigint\"", 0);
}

test "string completion: typeof on a single type" {
	const r = literalCompletionAt("function f(u: int64): boolean { return typeof u === \"^\"; }\n");
	assert labelCount(r) == 9;
	assert hasLabel(r, "int64") && hasLabel(r, "number");
}

test "string completion: typeof on a nullable union offers the tags only" {
	const r = literalCompletionAt("function f(u: int64 | string | null): boolean { return typeof u === \"^\"; }\n");
	assert labelCount(r) == 8;
	assert !hasLabel(r, "int64") && hasLabel(r, "number");
}

test "string completion: comparison offers the other operand's literals" {
	const r = literalCompletionAt("function f(k: \"a\" | \"b\"): boolean { return k === \"^\"; }\n");
	assert labelCount(r) == 2;
	assert hasLabel(r, "a") && hasLabel(r, "b");
}

test "string completion: literal on the left of a comparison" {
	const r = literalCompletionAt("function f(k: \"a\" | \"b\"): boolean { return \"^\" !== k; }\n");
	assert labelCount(r) == 2;
}

test "string completion: comparison against an aliased union" {
	const r = literalCompletionAt("type Dir = \"l\" | \"r\" | \"u\";\nfunction f(k: Dir): boolean { return k == \"^\"; }\n");
	assert labelCount(r) == 3;
	assert hasLabel(r, "u");
}

test "string completion: case offers the switch value's literals" {
	const r = literalCompletionAt("function f(k: \"a\" | \"b\"): void { switch (k) { case \"^\": break; } }\n");
	assert labelCount(r) == 2;
	assert hasLabel(r, "a") && hasLabel(r, "b");
}

test "string completion: case of typeof offers kinds and tags" {
	const r = literalCompletionAt("function f(u: int64 | string): void { switch (typeof u) { case \"^\": break; } }\n");
	assert labelCount(r) == 9;
	assert hasLabel(r, "int64");
}

test "string completion: call argument offers the parameter's literals" {
	const r = literalCompletionAt("function pick(m: \"up\" | \"down\"): void { }\nfunction g(): void { pick(\"^\"); }\n");
	assert labelCount(r) == 2;
	assert hasLabel(r, "up") && hasLabel(r, "down");
}

test "string completion: overloaded call argument offers every candidate's literals" {
	const r = literalCompletionAt("function pick(m: \"up\" | \"down\"): void;\nfunction pick(m: \"left\" | \"up\"): void;\nfunction pick(m: string): void { }\nfunction g(): void { pick(\"^\"); }\n");
	assert labelCount(r) == 3;
	assert hasLabel(r, "up") && hasLabel(r, "down") && hasLabel(r, "left");
}

test "string completion: initializer offers the declared type's literals" {
	const r = literalCompletionAt("const v: \"x\" | \"y\" = \"^\";\n");
	assert labelCount(r) == 2;
	assert hasLabel(r, "x") && hasLabel(r, "y");
}

test "string completion: assignment and return" {
	const a = literalCompletionAt("let w: \"p\" | \"q\" = \"p\";\nw = \"^\";\n");
	assert labelCount(a) == 2;
	const b = literalCompletionAt("function f(): \"m\" | \"n\" { return \"^\"; }\n");
	assert labelCount(b) == 2;
}

test "string completion: a typed prefix keeps the whole set" {
	const r = literalCompletionAt("function f(k: \"inc\" | \"dec\"): boolean { return k === \"in^\"; }\n");
	assert hasLabel(r, "inc") && hasLabel(r, "dec");
}

test "string completion: no identifier scope inside the quotes" {
	const r = literalCompletionAt("const other = 1;\nfunction f(k: \"a\" | \"b\"): boolean { return k === \"^\"; }\n");
	assert hasLabel(r, "a") && !hasLabel(r, "other") && !hasLabel(r, "const");
}

test "string completion: outside a string completion is unchanged" {
	const r = literalCompletionAt("const abc1 = \"ab\";\nconst t = abc^;\n");
	assert hasLabel(r, "abc1");
}
