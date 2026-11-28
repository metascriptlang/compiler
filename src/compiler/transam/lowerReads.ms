import { env } from "std/process";
import { appendFile, ensureDir, mkdirExclusive, writeFile } from "std/fs";
import { djb2 } from "std/hash";
import { Node, NodeKind, ExportDeclData, MacroDeclData, ProgramData, Symbol, SymbolKind, Type, TypeKind } from "../../ast/node";
import { forEachChild } from "../../ast/visitor";
import { hasSymbolKey, symbolKey } from "../../checker/symbol";
import { typeKey } from "../../checker/types";
import { nodeText } from "./hash";

const _dir = env.get("MSC_LOWER_READS");
const _treesOf = env.get("MSC_LOWER_READS_TREES");
const _codeOf = env.get("MSC_LOWER_READS_CODE");
let _current = "";
let _rowsFile = "";
const _reads = new HashMap<string, HashSet<string>>();
const _readsB = new HashMap<string, string[]>();
const _nodeMemo = new HashMap<Node, string>();
let _symMemo = new HashMap<Symbol, string>();
let _typeMemo = new HashMap<Type, string>();

export function resetLowerKeyMemos(): void {
	_symMemo = new HashMap<Symbol, string>();
	_typeMemo = new HashMap<Type, string>();
}

let _turn = "";
let _recording = false;

// Under the lowered unit store the head and the tail of every module record what they read, with no oracle files.
export function recordLowerTurns(on: boolean): void {
	_recording = on;
}

export function lowerReadsOn(): boolean {
	return _dir != "" || _turn != "";
}

export function lowerOracleOn(): boolean {
	return _dir != "";
}

export function beginTurnReads(modulePath: string): string {
	const previous = _turn;
	if (_recording) {
		if (modulePath != _current) _nodeMemo.clear();
		_turn = modulePath;
		_current = modulePath;
	}
	return previous;
}

export function endTurnReads(previous: string): void {
	if (!_recording) return;
	_turn = previous;
	_current = previous;
}

export function enterLowerReads(modulePath: string): string {
	const previous = _current;
	if (_dir != "") {
		if (modulePath != previous) _nodeMemo.clear();
		_current = modulePath;
	}
	return previous;
}

export function leaveLowerReads(previous: string): void {
	if (_dir != "") _current = previous;
}

// A read of a fact the module under lowering did not produce itself; `producer` "" means not known cheaply and is always kept.
export function recordLowerRead(producer: string, kind: string, key: string, digest: string): void {
	if (_current == "" || producer == _current) return;
	let rows = _reads.get(_current);
	if (rows == null) {
		rows = new HashSet<string>();
		_reads.set(_current, rows);
	}
	rows.add(`${kind}\t${key}\t${digest}`);
}

// C emission records the facts of other modules and of the whole program its text reads in the generator it runs in (emission runs on other threads), and the oracle writes them beside the module's text.
export function emitOracleOn(): boolean {
	return _dir != "";
}

// One row per emitted module in `rows.tsv.emit`: path, analysed tree digest as emission saw it, C text digest, emission reads; the C text itself next to it when MSC_LOWER_READS_CODE is a substring of the path.
export function recordEmitOracle(modulePath: string, tree: Node, code: string, reads: string[]): void {
	const text = lowerDigest(code);
	appendFile(`${oracleRowsFile()}.emit`, `${modulePath}\t${lowerTreeDigest(tree)}\t${text}\t${reads.map((row: string): string => row.replaceAll("\t", "\u001f")).join("\u001e")}\n`);
	if (_codeOf != "" && modulePath.contains(_codeOf)) writeFile(`${_rowsFile}.emit.${text}.txt`, code);
}

export function lowerReadsOf(modulePath: string): string[] {
	const rows: string[] = [];
	const held = _reads.get(modulePath);
	if (held != null) for (const row of held) rows.push(row);
	rows.sort();
	return rows;
}

export function lowerReadsBOf(modulePath: string): string[] {
	return _readsB.get(modulePath) ?? [];
}

export function lowerDigest(text: string): string {
	return `${djb2(text)}.${text.length}`;
}

export function lowerNodeDigest(node: Node | null): string {
	if (node == null) return "-";
	const memo = _nodeMemo.get(node);
	if (memo != null) return memo;
	const digest = lowerDigest(nodeText(node));
	_nodeMemo.set(node, digest);
	return digest;
}

export function lowerSymKey(sym: Symbol | null): string {
	if (sym == null) return "-";
	const memo = _symMemo.get(sym);
	if (memo != null) return memo;
	const key = symKeyText(sym);
	_symMemo.set(sym, key);
	return key;
}

export function lowerSymKeyOf(sym: Readonly<Symbol> | null): string {
	if (sym == null) return "-";
	return _symMemo.get(sym) ?? symKeyText(sym);
}

function symKeyText(sym: Readonly<Symbol>): string {
	if (!hasSymbolKey(sym)) {
		return `L:${sym.symbolKind as number}:${sym.name}:${sym.disamb}:${sym.symFlags.toItems().join(",")}:${sym.symbolType == null ? "-" : _typeMemo.get(sym.symbolType!) ?? typeKeyText(sym.symbolType!)}`;
	}
	try {
		return symbolKey(sym);
	} catch (e) {
		return `U:${sym.modulePath}:${sym.name}:${sym.disamb}`;
	}
}

export function lowerTypeKey(t: Type | null): string {
	if (t == null) return "-";
	const memo = _typeMemo.get(t);
	if (memo != null) return memo;
	const key = typeKeyText(t);
	_typeMemo.set(t, key);
	return key;
}

function typeKeyText(t: Readonly<Type>): string {
	try {
		return typeKey(t);
	} catch (e) {
		return `T:${t.kind as number}:${t.typeName}`;
	}
}

// An importer's expansion prepares a library macro's body in place, and the passes lower that body like any other (its temporaries shift the numbering of every later routine of the library), so the body as it stands when a phase of the library starts is an input of that phase.
export function noteMacroBodies(tree: Node, phase: string): void {
	if (tree.kind != NodeKind.Program) return;
	for (const stmt of (tree.data as ProgramData).programStmts) {
		const decl = stmt.kind == NodeKind.ExportDecl ? (stmt.data as ExportDeclData).exportedDecl : stmt;
		if (decl.kind == NodeKind.MacroDecl) recordLowerRead("", "macroBody", `${phase}:${(decl.data as MacroDeclData).macroDeclName}`, lowerNodeDigest(decl));
	}
}

// Structure by content (nodeText) plus, per node in preorder, its flags, symbol key and type key; field layouts behind a nominal type key and side tables keyed by Node stay outside.
export function loweredTreeText(tree: Node): string {
	const parts: string[] = [nodeText(tree)];
	const step = (n: Node): void => {
		parts.push(`${n.kind as number}|${n.flags.toItems().join(",")}|${lowerSymKey(n.resolvedSym)}|${lowerTypeKey(n.nodeType)}`);
		if (n.paramSyms != null) for (const p of n.paramSyms) parts.push(lowerSymKey(p));
		forEachChild(n, step);
	};
	step(tree);
	return parts.join("\n");
}

// Sink formals are rewritten program-wide between a module's transform and its analysis, and every read of a callee's formals goes through calledRoutineType, so that one read records the sink formals of the routine it took, under the call's own symbol, in the module the analysis runs for.
export function noteCalleeSinkFormals(call: Node, formals: readonly Unowned<Type>[] | null): void {
	const sym = call.resolvedSym;
	if (formals == null || sym == null || !lowerReadsOn()) return;
	recordLowerRead(sym.modulePath, "sinkFormals", lowerSymKey(sym), formals.map((f: Type): string => f.kind == TypeKind.Sink ? "1" : "0").join(""));
}

export function lowerTreeDigest(node: Node): string {
	return lowerDigest(loweredTreeText(node));
}

// The reads of a module's head and tail that a stored unit records and checks again before it is loaded.
export const UNIT_READ_KINDS = ["overrides", "asyncBody", "ctorBound", "iterOffer", "iterOffersAny", "hookOp"];

export function recordLowerOracle(modulePath: string, source: string, closureText: string, config: string, instances: string, entry: string, lowered: Node, unitKey: string, preHash: string): void {
	const reads = lowerReadsOf(modulePath);
	const unitReads = reads.filter((row: string): boolean => UNIT_READ_KINDS.includes(row.substring(0, row.indexOf("\t"))));
	const unit = lowerDigest(`${unitKey}\n${unitReads.join("\n")}`);
	const lean = lowerDigest([modulePath, lowerDigest(source), config, instances, reads.join("\n")].join("\n--\n"));
	const text = loweredTreeText(lowered);
	const hash = lowerDigest(text);
	appendOracleRow(lowerDigest(`${lean}\n${closureText}`), lean, hash, modulePath, entry, reads, instances.startsWith("unkeyed:") ? "unkeyed" : "keyed", unit, preHash);
	if (_treesOf != "" && modulePath.contains(_treesOf)) {
		writeFile(`${_rowsFile}.${hash}.txt`, text);
		writeFile(`${_rowsFile}.${hash}.inst.txt`, instances);
	}
}

function oracleRowsFile(): string {
	if (_rowsFile == "") {
		const made = ensureDir(_dir);
		if (!made.ok) throw new Error(`MSC_LOWER_READS: cannot create ${_dir}: ${made.error.message}`);
		let at = 0;
		while (!mkdirExclusive(`${_dir}/p${at}`).ok) at += 1;
		_rowsFile = `${_dir}/p${at}/rows.tsv`;
	}
	return _rowsFile;
}

export function recordUnitFacts(kind: string, unitPath: string, rows: string[]): void {
	const digest = lowerDigest(rows.join("\n"));
	appendFile(`${oracleRowsFile()}.facts`, `${kind}\t${unitPath}\t${rows.length}\t${digest}\n`);
	if (_treesOf != "" && unitPath.contains(_treesOf)) writeFile(`${_rowsFile}.${kind}.${digest}.txt`, rows.join("\n"));
}

// The reads a unit's calls take in the pass after analysis, which the unit's oracle row was written before; one line per unit.
export function recordUnitReadsB(unitPath: string, reads: string[]): void {
	const sorted = [...new HashSet<string>(reads)].sort();
	_readsB.set(unitPath, sorted);
	const digest = lowerDigest(sorted.join("\n"));
	appendFile(`${oracleRowsFile()}.readsB`, `${unitPath}\t${digest}\n`);
	if (_treesOf != "" && unitPath.contains(_treesOf)) writeFile(`${_rowsFile}.readsB.${digest}.txt`, sorted.join("\n"));
}

function appendOracleRow(inputKey: string, leanKey: string, loweredHash: string, modulePath: string, entry: string, reads: string[], instanceKind: string, unitKey: string, preHash: string): void {
	appendFile(oracleRowsFile(), `${inputKey}\t${leanKey}\t${loweredHash}\t${modulePath}\t${entry}\t${instanceKind}\t${reads.map((row: string): string => row.replaceAll("\t", "\u001f")).join("\u001e")}\t${unitKey}\t${preHash}\n`);
}

// Which constructor signatures of the classes a module declares have been bound to a routine of their own, which an importer's check does when a call picks one and which decides the routines the module lowers.
export function ctorBoundText(program: Node): string {
	const parts: string[] = [];
	const step = (n: Node): void => {
		if (n.kind == NodeKind.ClassDecl && n.resolvedSym != null) {
			const impl = n.resolvedSym!.ctorRoutine;
			if (impl != null) parts.push(`${lowerSymKey(n.resolvedSym)}:${impl.overloads.map((sig: Symbol): string => sig.ctorRoutine == null ? "0" : sig.ctorRoutine == impl ? "i" : "v").join("")}`);
		}
		forEachChild(n, step);
	};
	step(program);
	return lowerDigest(parts.join(","));
}
