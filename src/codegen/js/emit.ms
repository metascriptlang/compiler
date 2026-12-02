// JavaScript Codegen — Emit Helpers
//
// JSGenerator context, low-level emit functions.
// emitNode delegates to registered callback (set by jsgen.ms) to break circular imports.

import { Node, NodeKind, Symbol, TypeKind, BlockStmtData, VariableDeclData, ForOfStmtData, ForInStmtData, TryCatchStmtData, ArrowFunctionData, FunctionExprData, FunctionDeclData, MethodDeclData, ConstructorDeclData, ClassDeclData, IdentifierData, ObjectPatternPropData, MatchCaseData, DestructuringDeclData, ProgramData, ExportDeclData } from "../../ast/node";
import { forEachChild, anyDescendant, Visit } from "../../ast/visitor";
import { isScopeBoundary } from "../../ast/shape";
import { JsImportEntry, routineKindFlag } from "../../checker/context";
import { SourceInfo, createSourceInfo, recordSegment, internFile, internName, shiftLines } from "./sourcemap";
import { mangleModuleName, buildModuleNameRoots } from "../c/names";
import { DynamicModulePlan } from "../../module/graph";
import { dirname, relative } from "std/fs/path";


// ===== JS Generator =====

export class JSHelpers {
	copyKeys: string[];
	copyNames: string[];
	assignKeys: string[];
	assignNames: string[];
	keyKeys: string[];
	keyNames: string[];
	keyRuntime: boolean;
	classNameRuntime: boolean;
	lockedRuntime: boolean;
	actorRuntime: boolean;
	ctorBodyMarks: int32;
}

export function createJSHelpers(): JSHelpers {
	return { copyKeys: [], copyNames: [], assignKeys: [], assignNames: [], keyKeys: [], keyNames: [], keyRuntime: false, classNameRuntime: false, lockedRuntime: false, actorRuntime: false, ctorBodyMarks: 0 };
}

export class JSGenerator {
	buf: string[];
	indentLevel: int32;
	jsImports: JsImportEntry[];
	bundleMode: boolean;
	exportedNames: string[];
	bundleExportLocals: string[];
	importedNames: string[]; // track const-destructured names to avoid redeclaration in IIFEs
	thisName: string;
	staticSlots: string[]; // module-scope storage for `static` decls written inside bodies
	helpers: JSHelpers;
	// Multi-file emit (one ES module per source module). Names derive from the
	// export surface, imports derive from actual references — source import
	// statements only contribute side-effect ordering.
	multiFile: boolean;
	currentModulePath: string;
	currentFile: string;        // the module itself, or the instance file carved out of it
	layout: JsTreeLayout;
	importSpecKeys: string[];   // source import specifier → emitted specifier
	importSpecVals: string[];
	modExportKeys: string[];    // absolute module path → source-level export names
	modExportVals: string[][];
	modFunctionOwnerNames: string[][];
	neededModules: string[];    // cross-module references collected during emission
	neededNames: string[][];
	neededLocals: string[][];   // the binding each needed name takes in this module
	namespaceImportPaths: string[];
	namespaceImportLocals: string[];
	ownNamespaceAliases: HashSet<string>;
	declaredLocals: HashSet<string>;   // every name this module binds below top level; an import binding never takes one
	innerLocals: HashSet<string>;
	aliasedExports: string[];
	moduleRequests: string;     // source imports and re-exports, in source order, hoisted in front of the body
	namespaceModules: string[]; // names read through a namespace object: exported by their home, never imported
	namespaceNames: string[][];
	declaredNames: string[];    // every module-level binding this file declares
	ownFunctions: HashSet<Symbol>;  // the functions this file's program declares at module level
	isTestBuild: boolean;
	testNames: string[];        // parallel with testFuncs: declared name → wrapper fn
	testFuncs: string[];
	// Source map v3, recorded as the text is written.
	smap: boolean;
	sourceFile: string;
	smapInfo: SourceInfo;
	genLine: int32;           // 0-indexed line in the emitted JS
	genCol: int32;            // 0-indexed UTF-16 column, what the spec counts
	// A mark waits for the next non-blank byte, so indentation and separators
	// never take the position that belongs to the token.
	pendingLine: int32;       // 1-based .ms line, 0 = nothing pending
	pendingCol: int32;
	pendingName: int32;
	// The synthetic pid field while emitting an ActorDecl's synthesized class:
	// the constructor prologue stamps it and instance field defaults are
	// emitted as JS class fields (the tier-1 actor surface).
	actorHandle: Node | null;
	dynamicPlan: DynamicModulePlan;
	unitEnds: int32[];        // bundle mode: buf length after each top-level statement
	unitsRunOnLoad: boolean[];
}

export class JsTreeLayout {
	outRelOf: HashMap<string, string>;        // file key → path under the out root
	instanceFileOf: HashMap<string, string>;  // emitted instance name → file key
}

export function createJsTreeLayout(): JsTreeLayout {
	return { outRelOf: new HashMap<string, string>(), instanceFileOf: new HashMap<string, string>() };
}

export function createJSGenerator(): JSGenerator {
	return { buf: [], indentLevel: 0, jsImports: [], bundleMode: false, exportedNames: [], bundleExportLocals: [], importedNames: [], thisName: "this", staticSlots: [], helpers: createJSHelpers(),
		multiFile: false, currentModulePath: "", currentFile: "", layout: createJsTreeLayout(), importSpecKeys: [], importSpecVals: [], modExportKeys: [], modExportVals: [], modFunctionOwnerNames: [], neededModules: [], neededNames: [], neededLocals: [], namespaceImportPaths: [], namespaceImportLocals: [], ownNamespaceAliases: new HashSet<string>(), declaredLocals: new HashSet<string>(), innerLocals: new HashSet<string>(), aliasedExports: [], moduleRequests: "", namespaceModules: [], namespaceNames: [], declaredNames: [], ownFunctions: new HashSet<Symbol>(),
		isTestBuild: false, testNames: [], testFuncs: [],
		smap: false, sourceFile: "", smapInfo: createSourceInfo(),
		genLine: 0 as int32, genCol: 0 as int32,
		pendingLine: 0 as int32, pendingCol: 0 as int32, pendingName: -1 as int32,
		actorHandle: null, dynamicPlan: new DynamicModulePlan(), unitEnds: [], unitsRunOnLoad: [] };
}

export function recordNeededImport(gen: JSGenerator, modulePath: string, name: string): string {
	let at = -1;
	for (let i = 0; i < gen.neededModules.length; i += 1) {
		if (gen.neededModules[i] != modulePath) continue;
		at = i;
		for (let j = 0; j < gen.neededNames[i].length; j += 1) {
			if (gen.neededNames[i][j] == name) return gen.neededLocals[i][j];
		}
	}
	const local = importBindingTaken(gen, name) ? `${name}__${mangleModuleName(buildModuleNameRoots(), modulePath)}` : name;
	if (at < 0) {
		gen.neededModules.push(modulePath);
		gen.neededNames.push([]);
		gen.neededLocals.push([]);
		at = gen.neededModules.length - 1;
	}
	gen.neededNames[at].push(name);
	gen.neededLocals[at].push(local);
	return local;
}

export function recordNamespaceImport(gen: JSGenerator, modulePath: string, name: string): string {
	const at = gen.namespaceImportPaths.indexOf(modulePath);
	if (at >= 0) return gen.namespaceImportLocals[at];
	const local = importBindingTaken(gen, name) ? `${name}__${mangleModuleName(buildModuleNameRoots(), modulePath)}` : name;
	gen.namespaceImportPaths.push(modulePath);
	gen.namespaceImportLocals.push(local);
	return local;
}

export function recordNamespaceExport(gen: JSGenerator, modulePath: string, name: string): void {
	let at = gen.namespaceModules.indexOf(modulePath);
	if (at < 0) {
		gen.namespaceModules.push(modulePath);
		gen.namespaceNames.push([]);
		at = gen.namespaceModules.length - 1;
	}
	if (!gen.namespaceNames[at].includes(name)) gen.namespaceNames[at].push(name);
}

function importBindingTaken(gen: JSGenerator, local: string): boolean {
	for (const locals of gen.neededLocals) {
		for (const taken of locals) { if (taken == local) return true; }
	}
	return gen.declaredLocals.has(local) || moduleExportsName(gen, gen.currentModulePath, local);
}

function collectPatternNames(n: Node | null, out: HashSet<string>): void {
	if (n == null) return;
	if (n.kind == NodeKind.Identifier) out.add((n.data as IdentifierData).name);
	if (n.kind == NodeKind.ObjectPatternProp) out.add((n.data as ObjectPatternPropData).propKey);
	forEachChild(n, (c: Node): void => { collectPatternNames(c, out); });
}

function addNames(names: string[], out: HashSet<string>): void {
	for (const nm of names) out.add(nm);
}

export function collectDeclaredLocals(node: Node, out: HashSet<string>): void {
	match (node.kind) {
		NodeKind.VariableDecl => { out.add((node.data as VariableDeclData).declName); },
		NodeKind.ForOfStmt => {
			const d = node.data as ForOfStmtData;
			out.add(d.forOfBinding);
			collectPatternNames(d.forOfPattern, out);
		},
		NodeKind.ForInStmt => { out.add((node.data as ForInStmtData).forInBinding); },
		NodeKind.TryCatchStmt => { out.add((node.data as TryCatchStmtData).catchName); },
		NodeKind.ArrowFunction => { addNames((node.data as ArrowFunctionData).arrowParams, out); },
		NodeKind.FunctionExpr => { addNames((node.data as FunctionExprData).funcExprParams, out); },
		NodeKind.FunctionDecl => {
			const d = node.data as FunctionDeclData;
			out.add(d.fnName);
			addNames(d.params, out);
		},
		NodeKind.MethodDecl => { addNames((node.data as MethodDeclData).methodParams, out); },
		NodeKind.ConstructorDecl => { addNames((node.data as ConstructorDeclData).ctorParams, out); },
		NodeKind.ClassDecl => { out.add((node.data as ClassDeclData).className); },
		NodeKind.DestructuringDecl => { collectPatternNames((node.data as DestructuringDeclData).destrPattern, out); },
		NodeKind.MatchCase => {
			for (const p of (node.data as MatchCaseData).casePatterns) collectPatternNames(p, out);
		},
		_ => {},
	}
	forEachChild(node, (c: Node): void => { if (c != null) collectDeclaredLocals(c, out); });
}

export function declareBinding(gen: JSGenerator, name: string): void {
	if (gen.multiFile && gen.indentLevel == 0) gen.declaredNames.push(name);
}

export function importSpecifier(name: string, local: string): string {
	return local == name ? name : `${name} as ${local}`;
}

export function lookupImportSpec(gen: JSGenerator, specifier: string): string {
	for (let i = 0; i < gen.importSpecKeys.length; i += 1) {
		if (gen.importSpecKeys[i] == specifier) return gen.importSpecVals[i];
	}
	return "";
}

// Both arguments are '/'-separated paths relative to the same out root; the
// result is a node-resolvable specifier (always ./ or ../ prefixed).
export function relSpecBetween(fromRel: string, toRel: string): string {
	const spec = relative(dirname(`/${fromRel}`), `/${toRel}`);
	if (spec.startsWith(".")) return spec;
	return `./${spec}`;
}

export function lookupModuleSpec(gen: JSGenerator, fileKey: string): string {
	const from = gen.layout.outRelOf.get(gen.currentFile);
	const to = gen.layout.outRelOf.get(fileKey);
	if (from == null || to == null) return "";
	return relSpecBetween(from, to);
}

export function fileDeclaring(gen: JSGenerator, ownerPath: string, emitted: string): string {
	return gen.layout.instanceFileOf.get(emitted) ?? ownerPath;
}

export function moduleExportsName(gen: JSGenerator, modulePath: string, name: string): boolean {
	for (let i = 0; i < gen.modExportKeys.length; i += 1) {
		if (gen.modExportKeys[i] == modulePath) {
			for (const n of gen.modExportVals[i]) { if (n == name) return true; }
			return false;
		}
	}
	return false;
}

// ===== Typed Array Mapping (reference: arrayTypeForElemType) =====

export function jsTypedArrayName(elemKind: TypeKind): string {
	return match (elemKind) {
		TypeKind.Int8 => "globalThis.Int8Array",
		TypeKind.Int16 => "globalThis.Int16Array",
		TypeKind.Int32 => "globalThis.Int32Array",
		TypeKind.Int64 => "globalThis.BigInt64Array",
		TypeKind.Uint8 | TypeKind.Char | TypeKind.Boolean => "globalThis.Uint8Array",
		TypeKind.Uint16 => "globalThis.Uint16Array",
		TypeKind.Uint32 => "globalThis.Uint32Array",
		TypeKind.Uint64 => "globalThis.BigUint64Array",
		TypeKind.Float32 => "globalThis.Float32Array",
		TypeKind.Float64 | TypeKind.Number => "globalThis.Float64Array",
		_ => "",
	};
}

// ===== Callback Registration (breaks circular imports) =====

type EmitNodeFn = (gen: JSGenerator, node: Node) => void;

let emitNodeFn: EmitNodeFn = (gen: JSGenerator, node: Node): void => {};

export function registerEmitNode(fn: EmitNodeFn): void {
	emitNodeFn = fn;
}

export function emitNode(gen: JSGenerator, node: Node): void {
	emitNodeFn(gen, node);
}

// ===== Emit Helpers =====

// Lexer positions count from 1 on both axes; the map counts from 0 on both.
function flushPending(gen: JSGenerator): void {
	recordSegment(gen.smapInfo, gen.genLine, gen.genCol,
		internFile(gen.smapInfo, gen.sourceFile),
		(gen.pendingLine - 1) as int32, (gen.pendingCol - 1) as int32, gen.pendingName);
	gen.pendingLine = 0 as int32;
	gen.pendingName = -1 as int32;
}

// Source map columns count UTF-16 units, so a byte walk has to widen astral
// characters to the surrogate pair a debugger will see.
function advance(gen: JSGenerator, text: string): void {
	let i: int32 = 0;
	while (i < text.byteLength) {
		const b = text.byteAt(i);
		if (b == "\n".code) {
			gen.genLine += 1;
			gen.genCol = 0 as int32;
			i += 1;
		} else {
			if (gen.pendingLine > 0 && b != " ".code && b != "\t".code && b != "\r".code) {
				flushPending(gen);
			}
			if (b < 128) { gen.genCol += 1; i += 1; }
			else if (b < 224) { gen.genCol += 1; i += 2; }
			else if (b < 240) { gen.genCol += 1; i += 3; }
			else { gen.genCol += 2; i += 4; }
		}
	}
}

export function emit(gen: JSGenerator, text: string): void {
	gen.buf.push(text);
	if (gen.smap) advance(gen, text);
}

// Claims the next token emitted for `node`. A node that emits nothing of its
// own is overwritten by the child it delegates to, which is the better answer.
export function mark(gen: JSGenerator, node: Node): void {
	if (!gen.smap) return;
	if (node == null || node.location == null) return;
	// A synthetic node carries no column. Leaving the enclosing node's mark in
	// place points at real code instead of at the start of the line.
	if (node.location.line <= 0 || node.location.column <= 0) return;
	gen.pendingLine = node.location.line;
	gen.pendingCol = node.location.column;
	gen.pendingName = -1 as int32;
}

// Same as mark, plus the .ms name this token was renamed from.
export function markNamed(gen: JSGenerator, node: Node, original: string): void {
	if (!gen.smap) return;
	mark(gen, node);
	if (gen.pendingLine == 0 || original == "") return;
	gen.pendingName = internName(gen.smapInfo, original);
}

export function emitIndent(gen: JSGenerator): void {
	for (let i = 0; i < gen.indentLevel; i += 1) {
		emit(gen, "  ");
	}
}

export function emitLine(gen: JSGenerator, text: string): void {
	emitIndent(gen);
	emit(gen, text);
	emit(gen, "\n");
}

export function emitNewline(gen: JSGenerator): void {
	emit(gen, "\n");
}

// ===== Composite Emit Helpers =====

export function emitJoinedStrings(gen: JSGenerator, items: string[], sep: string): void {
	if (items.length == 0) return;
	emit(gen, items[0]);
	for (let i = 1; i < items.length; i += 1) {
		emit(gen, sep);
		emit(gen, items[i]);
	}
}

// Like emitJoinedStrings but applies safeJsName to each item (for parameter names).
export type SafeNameFn = (name: string) => string;
export function emitJoinedSafeStrings(gen: JSGenerator, items: string[], sep: string, safeFn: SafeNameFn): void {
	if (items.length == 0) return;
	emit(gen, safeFn(items[0]));
	for (let i = 1; i < items.length; i += 1) {
		emit(gen, sep);
		emit(gen, safeFn(items[i]));
	}
}

// Params carry no own location in the AST, so the declaration's position is
// the closest honest origin; the name still lets a debugger un-rename them.
export function emitJoinedSafeParams(gen: JSGenerator, declNode: Node, items: string[], sep: string, safeFn: SafeNameFn): void {
	if (items.length == 0) return;
	markNamed(gen, declNode, items[0]);
	emit(gen, safeFn(items[0]));
	for (let i = 1; i < items.length; i += 1) {
		emit(gen, sep);
		markNamed(gen, declNode, items[i]);
		emit(gen, safeFn(items[i]));
	}
}

export function emitJoinedNodes(gen: JSGenerator, items: Node[], sep: string): void {
	if (items.length == 0) return;
	emitNode(gen, items[0]);
	for (let i = 1; i < items.length; i += 1) {
		emit(gen, sep);
		emitNode(gen, items[i]);
	}
}

// Emit block content without indent prefix (for use after if/while/etc.)
export function emitBlockInline(gen: JSGenerator, node: Node): void {
	const d = node.data as BlockStmtData;
	emit(gen, "{\n");
	gen.indentLevel = gen.indentLevel + 1;
	for (const stmt of d.statements) {
		emitNode(gen, stmt);
	}
	gen.indentLevel = gen.indentLevel - 1;
	emitIndent(gen);
	emit(gen, "}");
}

// Emit block content or wrap single statement in block
export function emitBlockOrStmt(gen: JSGenerator, node: Node): void {
	if (node.kind == NodeKind.BlockStmt) {
		emitBlockInline(gen, node);
	} else {
		emit(gen, "{\n");
		gen.indentLevel = gen.indentLevel + 1;
		emitNode(gen, node);
		gen.indentLevel = gen.indentLevel - 1;
		emitIndent(gen);
		emit(gen, "}");
	}
}

// Emit function/method body or empty block
export function emitBodyOrEmpty(gen: JSGenerator, body: Node): void {
	if (body == null) {
		emit(gen, "{}");
	} else {
		emitBlockOrStmt(gen, body);
	}
}

// MS allows `await` inside a function that was not declared `async` (the C
// backend's asyncDesugar lowers every await to generator machinery whatever
// the declared flag). The JS backend keeps async/await native, so any body
// that still contains an AwaitExpr must be emitted `async` — declared or not.
// Pure syntax decision at emission; no semantic change on the C side.
export function needsAutoAsync(flags: string, body: Node): boolean {
	const kind = routineKindFlag(flags);
	if (kind == "async" || kind == "async_generator") return false;
	return body != null && containsOwnAwait(body);
}

// An `await` belongs to the nearest enclosing routine, so the walk stops at a nested routine or class.
export function containsOwnAwait(root: Node): boolean {
	return anyDescendant(root, (n: Node): Visit => {
		if (n.kind == NodeKind.AwaitExpr) return Visit.Hit;
		return n !== root && isScopeBoundary(n) ? Visit.Skip : Visit.Descend;
	});
}

// ===== Finalize =====

// The static slots go in front of everything the emitters wrote, so every
// position recorded during emission owes them their line count.
export function finalize(gen: JSGenerator): string {
	let result = "";
	let slotLines: int32 = 0;
	for (const slot of gen.staticSlots) {
		result = result + slot;
		if (gen.smap) {
			for (let i: int32 = 0; i < slot.byteLength; i += 1) {
				if (slot.byteAt(i) == "\n".code) slotLines += 1;
			}
		}
	}
	if (gen.smap) shiftLines(gen.smapInfo, slotLines);
	for (const chunk of gen.buf) {
		result = result + chunk;
	}
	return result;
}

// ===== String Escaping =====

// BYTE-PURE walk (same rule as escapeCString): a UTF-16-unit walk splits astral
// chars into lone-surrogate halves whose WTF-8 bytes are invalid UTF-8 in the
// output file. Plain bytes are copied in RUNS so multi-byte sequences stay
// intact; real lone surrogates (WTF-8 ED A0-BF ..) become \uXXXX escapes.
export function escapeJSString(s: string): string {
	let result = "";
	let runStart = 0;
	let i = 0;
	while (i < s.byteLength) {
		const b = s.byteAt(i);
		if (b == "\\".code || b == "\"".code || b == "\n".code
				|| b == "\r".code || b == "\t".code || b == 0) {
			if (runStart < i) result = result + s.byteSlice(runStart, i);
			result = result + match (b) {
				"\\".code => "\\\\",
				"\"".code => "\\\"",
				"\n".code => "\\n",
				"\r".code => "\\r",
				"\t".code => "\\t",
				_ => "\\x00",
			};
			i += 1;
			runStart = i;
		} else if (b == 237 && i + 2 < s.byteLength
				&& s.byteAt(i + 1) >= 160 && s.byteAt(i + 1) <= 191) {
			if (runStart < i) result = result + s.byteSlice(runStart, i);
			const cu = 53248 + (s.byteAt(i + 1) - 128) * 64 + (s.byteAt(i + 2) - 128);
			result = result + "\\u" + cu.toString(16).padStart(4, "0");
			i += 3;
			runStart = i;
		} else {
			i += 1;
		}
	}
	if (runStart < i) result = result + s.byteSlice(runStart, i);
	return result;
}

function isJsIdentifierName(name: string): boolean {
	if (name.byteLength == 0) return false;
	for (let i = 0; i < name.byteLength; i += 1) {
		const b = name.byteAt(i);
		const letter = (b >= "a".code && b <= "z".code) || (b >= "A".code && b <= "Z".code)
			|| b == "_".code || b == "$".code;
		if (!letter && (i == 0 || b < "0".code || b > "9".code)) return false;
	}
	return true;
}

export function jsPropertyKey(name: string): string {
	return isJsIdentifierName(name) ? name : "\"" + escapeJSString(name) + "\"";
}

export function jsPropertyAccess(name: string, optional: boolean = false): string {
	if (isJsIdentifierName(name)) return (optional ? "?." : ".") + name;
	return (optional ? "?.[" : "[") + jsPropertyKey(name) + "]";
}

export function identFromKey(key: string): string {
	let out = "";
	for (let i = 0; i < key.byteLength; i += 1) {
		const b = key.byteAt(i);
		const isAlnum = (b >= "a".code && b <= "z".code) || (b >= "A".code && b <= "Z".code) || (b >= "0".code && b <= "9".code);
		out = isAlnum ? out + key.byteSlice(i, i + 1) : out + "_" + b.toString(16).padStart(2, "0");
	}
	return out;
}

// ===== Import Path Conversion =====

export function convertImportPath(path: string): string {
	if (path.length >= 3) {
		const suffix = path.slice(path.length - 3, path.length);
		if (suffix == ".ms") {
			return path.slice(0, path.length - 3) + ".js";
		}
	}
	return path;
}

// ===== Tests =====
test "StringBuf accumulation" {
	const gen = createJSGenerator();
	emit(gen, "hello");
	emit(gen, " ");
	emit(gen, "world");
	assert finalize(gen) == "hello world";
}

test "indentation" {
	const gen = createJSGenerator();
	gen.indentLevel = 2;
	emitIndent(gen);
	emit(gen, "x");
	assert finalize(gen) == "    x";
}

test "emitLine" {
	const gen = createJSGenerator();
	emitLine(gen, "const x = 1;");
	assert finalize(gen) == "const x = 1;\n";
}

test "escapeJSString basics" {
	assert escapeJSString("hello") == "hello";
	assert escapeJSString("a\\b") == "a\\\\b";
}

test "escapeJSString keeps astral runs, escapes lone surrogates" {
	const astral = fromCodePoint(128512);
	assert escapeJSString(astral) == astral;
	assert escapeJSString(fromCodePoint(55296)) == "\\" + "ud800";
	assert escapeJSString(fromCodePoint(57343)) == "\\" + "udfff";
}

test "jsPropertyKey quotes exactly the names that are not identifiers" {
	assert jsPropertyKey("plain") == "plain";
	assert jsPropertyKey("$_a9") == "$_a9";
	assert jsPropertyKey("data-probe") == "\"data-probe\"";
	assert jsPropertyKey("42") == "\"42\"";
	assert jsPropertyKey("1e3") == "\"1e3\"";
	assert jsPropertyKey("") == "\"\"";
	assert jsPropertyKey("q\"b\\s") == "\"q\\\"b\\\\s\"";
	assert jsPropertyKey("é") == "\"é\"";
}

test "jsPropertyAccess brackets a name that is not an identifier" {
	assert jsPropertyAccess("plain") == ".plain";
	assert jsPropertyAccess("plain", true) == "?.plain";
	assert jsPropertyAccess("aria-label") == "[\"aria-label\"]";
	assert jsPropertyAccess("aria-label", true) == "?.[\"aria-label\"]";
}

test "identFromKey spells every byte below 0x10 with two hex digits" {
	assert identFromKey("a:b") == "a_3ab";
	assert identFromKey("\x01" + "f") == "_01f";
	assert identFromKey("\x01" + "f") != identFromKey("\x1f");
}

test "convertImportPath" {
	assert convertImportPath("./module.ms") == "./module.js";
	assert convertImportPath("./module") == "./module";
	assert convertImportPath("std/testing") == "std/testing";
}

export function collectInnerLocals(program: Node, out: HashSet<string>): void {
	for (const stmt of (program.data as ProgramData).programStmts) {
		const decl = stmt.kind == NodeKind.ExportDecl ? (stmt.data as ExportDeclData).exportedDecl : stmt;
		if (decl == null) continue;
		const bindsTopLevel = decl.kind == NodeKind.FunctionDecl || decl.kind == NodeKind.VariableDecl
			|| decl.kind == NodeKind.DestructuringDecl || decl.kind == NodeKind.ClassDecl;
		if (!bindsTopLevel) {
			collectDeclaredLocals(decl, out);
			continue;
		}
		if (decl.kind == NodeKind.FunctionDecl) addNames((decl.data as FunctionDeclData).params, out);
		forEachChild(decl, (c: Node): void => { if (c != null) collectDeclaredLocals(c, out); });
	}
}
