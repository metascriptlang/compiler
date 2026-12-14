import { env } from "std/process";
import { appendFile, ensureDir, mkdirExclusive, writeFile } from "std/fs";
import { djb2 } from "std/hash";
import { Node, NodeKind, CallExprData, DecoratedDeclData, ExportDeclData, MacroDeclData, ProgramData, Symbol, Type, TypeKind } from "../../ast/node";
import { forEachChild } from "../../ast/visitor";
import { SymbolFlag, findOverloadImpl, hasFlag, hasSymbolKey, overloadWinner, symbolKey } from "../../checker/symbol";
import { typeKey } from "../../checker/types";
import { nodeText, nodeDigest, streamNodeText, streamMoreText, streamedDigestOf } from "./hash";
import { flowStart, flowStop, flowTally } from "../flows";

const _dir = env.get("MSC_LOWER_READS");
const _treesOf = env.get("MSC_LOWER_READS_TREES");
const _codeOf = env.get("MSC_LOWER_READS_CODE");
let _current = "";
let _rowsFile = "";
const _reads = new HashMap<string, HashSet<string>>();
const _readsB = new HashMap<string, string[]>();
const _nodeMemo = new HashMap<Node, string>();
let _symMemo = new HashMap<Symbol, string>();

export function resetLowerKeyMemos(): void {
	_symMemo = new HashMap<Symbol, string>();
}

export class LowerKeyMemosState {
	symbols: HashMap<Symbol, string>;
}

export function swapLowerKeyMemos(next: LowerKeyMemosState | null): LowerKeyMemosState {
	const prev: LowerKeyMemosState = { symbols: _symMemo };
	resetLowerKeyMemos();
	if (next != null) {
		_symMemo = next.symbols;
	}
	return prev;
}

let _turn = "";
let _recording = false;
let _bodyWindow = false;
let _bodyCheck = false;
const _bodyDigests = new HashMap<Node, string>();
const _sealed = new HashSet<string>();
const _late: string[] = [];
const _fromRows = env.get("MSC_SETTLE_FROM_ROWS") == "1";
let _produce = env.get("MSC_LOWER_A") == "1" || env.get("MSC_LOWER_A_ROUNDTRIP") == "1";
let _producedAt: HashSet<int64> | null = null;
const _produced = new HashMap<string, HashSet<int64>>();
const _published = new HashMap<string, HashSet<int64>>();
const _kindKeys = new HashMap<string, HashMap<string, int32>>();
const _rowKinds: string[] = [];
const _rowKeys: string[] = [];
const _valueIds = new HashMap<string, int32>();
const _values: string[] = [];
const _unitFacts = new HashMap<string, string[][]>();
let _seenOn = false;
const _seen = new HashSet<int64>();
const _seenKeys = new HashSet<int32>();

// Under the lowered unit store the head and the tail of every module record what they read, with no oracle files.
export function recordLowerTurns(on: boolean): void {
	_recording = on;
}

// A stage-A unit holds every read of its module with the value read; this recorder keeps the same set as the oracle, as ids, and none of the oracle's rows, texts or files.
export function recordProducedReads(on: boolean): void {
	_produce = on;
	_producedAt = null;
	_programNow.clear();
	_constVerdictsNow = null;
	_produced.clear();
	_published.clear();
	_kindKeys.clear();
	_rowKinds.length = 0;
	_rowKeys.length = 0;
	_valueIds.clear();
	_values.length = 0;
	_unitFacts.clear();
	_seen.clear();
	_seenKeys.clear();
	_bodyWindow = false;
	_bodyDigests.clear();
	_sealed.clear();
}

// Every value any module has read of a fact so far in this build, so that a unit stored with a read of it can be compared before the module that stored it is analysed.
export function recordSeenReads(on: boolean): void {
	_seenOn = on;
	_seen.clear();
	_seenKeys.clear();
}

// 0 when no read of this fact has been taken yet in this build, 1 when some read took this value of it, 2 when the reads so far took other values.
export function settledRead(kind: string, key: string, value: string): int32 {
	const programNow = _programNow.get(kind);
	if (programNow != null) {
		const now = programNow(key);
		return now == null ? 0 : now == value ? 1 : 2;
	}
	if (kind == CONST_VERDICT_READ && _constVerdictsNow != null) {
		const now = _constVerdictsNow.get(key) ?? null;
		return now == null ? 0 : now == value ? 1 : 2;
	}
	const keys = _kindKeys.get(kind);
	if (keys == null) return 0;
	const id: int32 = keys.get(key) ?? -1;
	if (id < 0 || !_seenKeys.has(id)) return 0;
	const held: int32 = _valueIds.get(value) ?? -1;
	if (held >= 0 && _seen.has(((id as int64) << 32) | (held as int64))) return 1;
	return 2;
}

let _nowOf: ((kind: string, key: string) => string | null) | null = null;
const _programNow = new HashMap<string, (key: string) => string | null>();

let _constVerdictsNow: HashMap<string, string> | null = null;

export const SUBCLASSES_READ = "subclasses";
export const CONST_VERDICT_READ = "constVerdict";
export const HELD_READ = "held";
export const PROGRAM_READ_KINDS = [SUBCLASSES_READ, HELD_READ];

// What a walk got from the subclasses of a class, or from the types accepted behind an interface or record, is a fact of the whole program, final once every module is checked: from here a stored read of it is answered by the program as it stands.
export function answerProgramReads(kind: string, now: (key: string) => string | null): void {
	_programNow.set(kind, now);
}

export function programReadNow(kind: string, key: string): string | null {
	const now = _programNow.get(kind);
	if (now == null) throw new Error(`internal: the ${kind} fact '${key}' is asked before the build can answer it`);
	return now(key);
}

// A module const's verdict is settled once the whole graph is checked: from there a stored read of it is answered by the verdicts this build judged.
export function answerConstVerdictReads(verdicts: HashMap<string, string>): void {
	_constVerdictsNow = verdicts;
}

// The module whose reads are being recorded, "" outside one.
export function lowerReadsModule(): string {
	return _current;
}

// From here every read of a fact the settled tables answer must take the value the tables gave before analysis, or the build stops naming the fact.
export function armSettledReads(nowOf: (kind: string, key: string) => string | null): void {
	_nowOf = nowOf;
}

export function lowerReadsOn(): boolean {
	return _dir != "" || _turn != "" || _produce;
}

export function lowerOracleOn(): boolean {
	return _dir != "";
}

// The per-unit rows of the whole-program passes are collected for the oracle's check and for the rows a stage-A unit stores.
export function lowerRowsOn(): boolean {
	return _dir != "" || _produce;
}

// Every module counts as green by its rows: the whole-program passes that take rows settle from the rows alone, so a build that holds the rows and not the trees gives the same facts.
export function settleFromRows(): boolean {
	return _fromRows;
}

function setCurrent(modulePath: string): void {
	_current = modulePath;
	_producedAt = null;
}

export function beginTurnReads(modulePath: string): string {
	const previous = _turn;
	if (_recording) {
		if (modulePath != _current) _nodeMemo.clear();
		_turn = modulePath;
		setCurrent(modulePath);
	}
	return previous;
}

export function endTurnReads(previous: string): void {
	if (!_recording) return;
	_turn = previous;
	setCurrent(previous);
}

export function enterLowerReads(modulePath: string): string {
	const previous = _current;
	if (_dir != "" || _produce) {
		if (modulePath != previous) _nodeMemo.clear();
		setCurrent(modulePath);
	}
	return previous;
}

export function leaveLowerReads(previous: string): void {
	if (_dir != "" || _produce) setCurrent(previous);
}

// A read of a fact the module under lowering did not produce itself; `producer` "" means not known cheaply and is always kept.
export function recordLowerRead(producer: string, kind: string, key: string, digest: string): void {
	if (_current == "" || producer == _current) return;
	if (_nowOf != null) {
		const now = _nowOf(kind, key);
		if (now != null && now != digest) throw new Error(`internal: the read of ${kind} '${key}' took '${digest}' in ${_current}, the settled tables gave '${now}' before analysis`);
	}
	if (_produce) {
		if (_turn != "" && !UNIT_READ_KINDS.includes(kind)) return;
		addProduced(kind, key, digest);
		if (producer != "") addPublished(producer, kind, key, digest);
		if (_dir == "") return;
	}
	let rows = _reads.get(_current);
	if (rows == null) {
		rows = new HashSet<string>();
		_reads.set(_current, rows);
	}
	rows.add(`${kind}\t${key}\t${digest}`);
}

function addProduced(kind: string, key: string, digest: string): void {
	let set = _producedAt;
	if (set == null) {
		set = _produced.get(_current);
		if (set == null) {
			set = new HashSet<int64>();
			_produced.set(_current, set);
		}
		_producedAt = set;
	}
	const id = readId(kind, key, digest);
	set.add(id);
	if (_seenOn) {
		_seen.add(id);
		_seenKeys.add((id >> 32) as int32);
	}
}

// What a reader saw of a fact the producer module owns, kept under the producer: the values a stored unit of the producer would have to publish again for its readers to stay valid.
function addPublished(producer: string, kind: string, key: string, digest: string): void {
	let set = _published.get(producer);
	if (set == null) {
		set = new HashSet<int64>();
		_published.set(producer, set);
	}
	set.add(readId(kind, key, digest));
}

function readId(kind: string, key: string, digest: string): int64 {
	let keys = _kindKeys.get(kind);
	if (keys == null) {
		keys = new HashMap<string, int32>();
		_kindKeys.set(kind, keys);
	}
	let id: int32 = keys.get(key) ?? -1;
	if (id < 0) {
		id = _rowKinds.length as int32;
		keys.set(key, id);
		_rowKinds.push(kind);
		_rowKeys.push(key);
	}
	let value: int32 = _valueIds.get(digest) ?? -1;
	if (value < 0) {
		value = _values.length as int32;
		_valueIds.set(digest, value);
		_values.push(digest);
	}
	return ((id as int64) << 32) | (value as int64);
}

// The sorted, distinct values readers took from a module's facts, as `kind key value` rows.
export function publishedOf(modulePath: string): string[] {
	const rows: string[] = [];
	const held = _published.get(modulePath);
	if (held != null) {
		for (const pair of held) {
			const id = (pair >> 32) as int32;
			rows.push(`${_rowKinds[id]}\t${_rowKeys[id]}\t${_values[(pair & 4294967295) as int32]}`);
		}
	}
	rows.sort();
	const distinct: string[] = [];
	for (const row of rows) if (distinct.length == 0 || distinct[distinct.length - 1] != row) distinct.push(row);
	return distinct;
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
	return _produce ? producedReadsOf(modulePath) : oracleReadsOf(modulePath);
}

function oracleReadsOf(modulePath: string): string[] {
	const rows: string[] = [];
	const held = _reads.get(modulePath);
	if (held != null) for (const row of held) rows.push(row);
	rows.sort();
	return rows;
}

function producedReadsOf(modulePath: string): string[] {
	const f0 = flowStart();
	const rows: string[] = [];
	const held = _produced.get(modulePath);
	if (held != null) {
		for (const pair of held) {
			const id = (pair >> 32) as int32;
			rows.push(`${_rowKinds[id]}\t${_rowKeys[id]}\t${_values[(pair & 4294967295) as int32]}`);
		}
	}
	rows.sort();
	const distinct: string[] = [];
	for (const row of rows) if (distinct.length == 0 || distinct[distinct.length - 1] != row) distinct.push(row);
	flowStop("a.readRows", f0);
	flowTally("a.readRows.rows", distinct.length);
	return distinct;
}

export function checkProducedReads(modulePaths: string[]): void {
	if (!_produce) return;
	const found: string[] = [];
	let differing = 0;
	for (const path of modulePaths) {
		if (_dir == "") break;
		const made = producedReadsOf(path);
		const held = oracleReadsOf(path);
		let why = made.length != held.length ? `${made.length} rows against ${held.length}` : "";
		for (let i = 0; why == "" && i < made.length; i += 1) if (made[i] != held[i]) why = `row ${i + 1} '${made[i]}' against '${held[i]}'`;
		if (why == "") continue;
		differing += 1;
		if (found.length < 5) found.push(`${path}: ${why}`);
	}
	if (differing > 0) throw new Error(`internal: production reads of ${differing} modules differ from the oracle's: ${found.join("; ")}`);
	if (_late.length > 0) throw new Error(`internal: ${_late.length} routine bodies were first digested after the analysis of their module started, e.g. ${_late.slice(0, 4).join("; ")}`);
}

export function lowerReadsBOf(modulePath: string): string[] {
	return _readsB.get(modulePath) ?? [];
}

export function lowerDigest(text: string): string {
	return `${djb2(text)}.${text.length}`;
}

export function lowerNodeDigest(node: Node | null): string {
	if (node == null) return "-";
	if (_bodyWindow) return bodyDigest(node);
	const memo = _nodeMemo.get(node);
	if (memo != null) return memo;
	const digest = lowerDigest(nodeText(node));
	_nodeMemo.set(node, digest);
	return digest;
}

// Injection rewrites a module's bodies in place, so inside the analysis window a body is digested once, before its module's analysis starts, and every reader gets that digest. The check switch compares each early digest with the body at that moment and refuses a body first digested after its module started.
export function beginBodyDigests(check: boolean): void {
	_bodyDigests.clear();
	_sealed.clear();
	_late.length = 0;
	_bodyWindow = true;
	_bodyCheck = check;
}

export function endBodyDigests(): void {
	flowTally("a2.bodyDigests.nodes", _bodyDigests.size);
	_bodyDigests.clear();
	_sealed.clear();
	_bodyWindow = false;
}

function bodyDigest(node: Node): string {
	const memo = _bodyDigests.get(node);
	if (memo != null) return memo;
	const sym = node.resolvedSym;
	if (_bodyCheck && sym != null && _sealed.has(sym.modulePath)) _late.push(lowerSymKey(sym));
	const digest = streamedDigest(node);
	_bodyDigests.set(node, digest);
	return digest;
}

function streamedDigest(node: Node): string {
	const digest = nodeDigest(node);
	if (_bodyCheck && digest != lowerDigest(nodeText(node))) throw new Error(`internal: the streamed digest ${digest} of the body of ${lowerSymKey(node.resolvedSym)} is not the digest of its text`);
	return digest;
}

export function noteBodiesBeforeAnalysis(modulePath: string, tree: Node): void {
	if (!_bodyWindow || tree.kind != NodeKind.Program) return;
	const f0 = flowStart();
	for (const stmt of (tree.data as ProgramData).programStmts) {
		let decl: Node | null = stmt;
		if (decl.kind == NodeKind.DecoratedDecl) decl = (decl.data as DecoratedDeclData).decoratedNode;
		if (decl != null && decl.kind == NodeKind.ExportDecl) decl = (decl.data as ExportDeclData).exportedDecl;
		if (decl != null && decl.kind == NodeKind.DecoratedDecl) decl = (decl.data as DecoratedDeclData).decoratedNode;
		if (decl == null || decl.resolvedSym == null || (decl.kind != NodeKind.FunctionDecl && decl.kind != NodeKind.ClassDecl)) continue;
		const held = _bodyDigests.get(decl);
		if (held == null) {
			_bodyDigests.set(decl, streamedDigest(decl));
		} else if (_bodyCheck) {
			const now = nodeDigest(decl);
			if (now != held) throw new Error(`internal: the body of ${lowerSymKey(decl.resolvedSym)} in ${modulePath} was digested as ${held} and is ${now} when its analysis starts`);
		}
	}
	_sealed.add(modulePath);
	flowStop("a2.bodyDigests", f0);
}

// A key is memoised only when nothing it spells can change after the first ask: a local's key names its flags and type, which analysis rewrites, and a generic instance's names the module that homes it, which routing sets, so those are spelled again at each ask.
export function lowerSymKey(sym: Symbol | null): string {
	if (sym == null) return "-";
	if (!keyIsFixed(sym)) return symKeyText(sym);
	const memo = _symMemo.get(sym);
	if (memo != null) return memo;
	const key = symKeyText(sym);
	_symMemo.set(sym, key);
	return key;
}

export function keyIsFixed(sym: Readonly<Symbol>): boolean {
	if (sym.typeParamOwner != null) return keyIsFixed(sym.typeParamOwner);
	return hasSymbolKey(sym) && sym.instantiatedFrom == null;
}

export function lowerSymKeyOf(sym: Readonly<Symbol> | null): string {
	if (sym == null) return "-";
	return _symMemo.get(sym) ?? symKeyText(sym);
}

function symKeyText(sym: Readonly<Symbol>): string {
	if (!hasSymbolKey(sym)) return localKeyText(sym.symFlags.toItems().join(","), sym, lowerTypeKey(sym.symbolType));
	try {
		const base = symbolKey(sym);
		if (sym.instantiatedFrom == null || sym.symbolType == null) return base;
		return `${base}@${typeKey(sym.symbolType)}`;
	} catch (e) {
		return `U:${sym.modulePath}:${sym.name}:${sym.disamb}`;
	}
}

export function localKeyText(flags: string, sym: Readonly<Symbol>, typeText: string): string {
	return `L:${sym.symbolKind as number}:${sym.name}:${sym.disamb}:${flags}:${typeText}`;
}

export function lowerTypeKey(t: Readonly<Type> | null): string {
	return t == null ? "-" : typeKeyText(t);
}

function typeKeyText(t: Readonly<Type>): string {
	try {
		return typeKey(t);
	} catch (e) {
		return `T:${t.kind as number}:${t.typeName}`;
	}
}

// The passes lower a library macro's body like any other (its temporaries shift the numbering of every later routine of the library), so the body as it stands when a phase of the library starts is an input of that phase; an importer's expansion works on its own copy and leaves it as declared.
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
	treeLines(tree, (line: string): void => {
		parts.push(line);
	});
	return parts.join("\n");
}

function treeLines(tree: Node, emit: (line: string) => void): void {
	const typeKeys = new HashMap<Type, string>();
	const typeKeyOf = (t: Type | null): string => {
		if (t == null) return "-";
		const known = typeKeys.get(t);
		if (known != null) return known;
		const key = typeKeyText(t);
		typeKeys.set(t, key);
		return key;
	};
	const localKeys = new HashMap<Symbol, string>();
	const symKeyOf = (sym: Symbol | null): string => {
		if (sym == null || hasSymbolKey(sym)) return lowerSymKey(sym);
		const known = localKeys.get(sym);
		if (known != null) return known;
		const key = localKeyText(sym.symFlags.toItems().join(","), sym, typeKeyOf(sym.symbolType));
		localKeys.set(sym, key);
		return key;
	};
	const step = (n: Node): void => {
		emit(`${n.kind as number}|${n.flags as uint64}|${symKeyOf(n.resolvedSym)}|${typeKeyOf(n.nodeType)}`);
		if (n.paramSyms != null) for (const p of n.paramSyms) emit(symKeyOf(p));
		forEachChild(n, step);
	};
	step(tree);
}

// Sink formals are rewritten program-wide between a module's transform and its analysis, and every read of a callee's formals goes through calledRoutineType, so that one read records the sink formals of the routine it took, under the symbol of the overload the call runs, in the module the analysis runs for.
export function noteCalleeSinkFormals(call: Node, formals: readonly Unowned<Type>[] | null): void {
	const sym = call.resolvedSym;
	if (formals == null || sym == null || !lowerReadsOn()) return;
	let callee: Symbol = sym;
	if (sym.symbolType != null && sym.symbolType.kind == TypeKind.Function) {
		const winner = overloadWinner(sym, (call.data as CallExprData).resolvedOverloadIdx);
		const impl = hasFlag(winner, SymbolFlag.OverloadSig) ? findOverloadImpl(sym) : winner;
		if (impl != null && impl.symbolType != null) callee = impl;
	}
	if (_current == "" || callee.modulePath == _current) return;
	noteCalleeFormals(callee, formals);
}

let _calleeKeys: string[] | null = null;
let _formalsRows: string[] | null = null;

// The callees whose formals a routine's walk reads, by key, so a unit that stands by its rows takes the same reads at the same point; a local's or a field's is answered without a fact.
export function captureCalleeKeys(into: string[] | null): void {
	_calleeKeys = into;
}

// Every sink-formals read taken while set, as `module key formals`, for the oracle that compares a pass standing on rows with the walk.
export function captureSinkFormalsRows(into: string[] | null): void {
	_formalsRows = into;
}

function noteCalleeFormals(callee: Symbol, formals: readonly Unowned<Type>[]): void {
	const key = lowerSymKey(callee);
	const text = sinkFormalsText(formals);
	if (_calleeKeys != null && !key.startsWith("L:") && !key.startsWith("field:")) _calleeKeys.push(key);
	if (_formalsRows != null) _formalsRows.push(`${_current}\t${key}\t${text}`);
	recordLowerRead(callee.modulePath, "sinkFormals", key, text);
}

// The read the walk's call of `callee` takes, taken for a routine that stands by its stored rows, with the formals the callee has now.
export function replayCalleeSinkFormals(callee: Symbol): void {
	if (!lowerReadsOn() || _current == "" || callee.modulePath == _current || callee.symbolType == null) return;
	noteCalleeFormals(callee, callee.symbolType.typeChildren);
}

export function sinkFormalsText(formals: readonly Unowned<Type>[]): string {
	return formals.map((f: Type): string => f.kind == TypeKind.Sink ? "1" : "0").join("");
}

export function lowerTreeDigest(node: Node): string {
	const h = streamNodeText(node);
	treeLines(node, (line: string): void => {
		streamMoreText(h, "\n");
		streamMoreText(h, line);
	});
	return streamedDigestOf(h);
}

// The reads of a module's head and tail that a stored unit records and checks again before it is loaded.
export const UNIT_READ_KINDS: readonly string[] = ["overrides", "asyncBody", "ctorBound", "iterOffer", "iterOffersAny", "hookOp", CONST_VERDICT_READ, SUBCLASSES_READ, HELD_READ];

export function recordLowerOracle(modulePath: string, source: string, closureText: string, config: string, instances: string, entry: string, lowered: Node, unitKey: string, preHash: string): void {
	const reads = oracleReadsOf(modulePath);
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

// The rows each pass recorded for a unit, one list per kind, its first element the kind.
export function producedFactsOf(unitPath: string): string[][] {
	return _unitFacts.get(unitPath) ?? [];
}

let _factsMuted = false;

// While the oracle walks the trees a second time, the rows the first run recorded stay the ones recorded.
export function muteUnitFacts(on: boolean): void {
	_factsMuted = on;
}

export function recordUnitFacts(kind: string, unitPath: string, rows: string[]): void {
	if (_factsMuted) return;
	if (_produce) {
		let held = _unitFacts.get(unitPath);
		if (held == null) {
			held = [];
			_unitFacts.set(unitPath, held);
		}
		for (const list of held) if (list[0] == kind) throw new Error(`internal: the '${kind}' rows of ${unitPath} are recorded twice`);
		held.push([kind, ...rows]);
	}
	if (_dir == "") return;
	const digest = lowerDigest(rows.join("\n"));
	appendFile(`${oracleRowsFile()}.facts`, `${kind}\t${unitPath}\t${rows.length}\t${digest}\n`);
	if (_treesOf != "" && unitPath.contains(_treesOf)) writeFile(`${_rowsFile}.${kind}.${digest}.txt`, rows.join("\n"));
}

// The reads a unit's calls take in the pass after analysis, which the unit's oracle row was written before; one line per unit.
export function recordUnitReadsB(unitPath: string, reads: string[]): void {
	const sorted = [...new HashSet<string>(reads)].sort();
	_readsB.set(unitPath, sorted);
	if (_dir == "") return;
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
