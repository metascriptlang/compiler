import { ensureDir, readFile, exists, readDir } from "std/fs";
import { hashContent } from "../../utils/contentHash";
import { escapeP, unescapeP } from "../../checker/rowCodec";
import { checkedRowPayload } from "../../checker/stdUnit";
import { LoweredGuard, loweredTextId, loweredSourceDigest, stageTStem, publishUnitFile, unitModuleKey } from "./lowered";
import { Node, NodeKind, Symbol, Type, TypeKind, AttachedOp, ProgramData, ExportDeclData, DecoratedDeclData } from "../../ast/node";
import { ModuleNameRoots, rootedModuleKey } from "../../codegen/c/names";
import { forEachChild } from "../../ast/visitor";
import { env } from "std/process";
import { emitStoreOn, CEmissionFacts, AliveSet, aliveSetHasSym } from "../../codegen/c/context";
import { lowerTreeDigest } from "./lowerReads";
import { emitSymKeyIn, symReadDigest, shapeReadDigest, typeInfoDemandDigest, typeKeyIn, opKeyOfTypeKey, isOpKeyText, UNKEYABLE } from "../../codegen/c/types";
import { headerIncludes } from "../../module/cimport/emit";
import { placedInstanceOf } from "../../checker/instantiate";
import { TypeInfoKind } from "../../codegen/c/context";
import { flowStart, flowStop, flowTally, flowAddMs } from "../flows";

// A module's emitted C beside its lowered unit: the text, its digest, its content hash and byte length (which name its object), the four init flags the dispatcher reads, the unit key it was emitted from and the emission reads that text took.
// The inline bodies other modules copy stay in the unit of the same key, which a later reader decodes on demand.
const EMITTED_MAGIC = "MSE2";

// "" writes nothing; any other value writes a record per module after C emission, beside the units of MSC_LOWER_UNITS in rw or write mode.
export function emittedMode(): string {
	return emitStoreOn() ? "write" : "";
}

export class EmittedToWrite {
	modPath: string = "";
	key: string = "";
	rawSource: string = "";
	code: string = "";
	hasDatInit: boolean = false;
	hasInit: boolean = false;
	hasDeinit: boolean = false;
	immortalizes: boolean = false;
	reads: string[] = [];
	readsRecorded: boolean = false;
	program: Node = null as unknown as Node;
}

export class EmittedRecord {
	reason: string = "";
	code: string = "";
	textId: string = "";
	textHash: string = "";
	textBytes: string = "";
	hasDatInit: boolean = false;
	hasInit: boolean = false;
	hasDeinit: boolean = false;
	immortalizes: boolean = false;
	inlineUnit: string = "";
	readsRecorded: boolean = false;
	readsId: string = "";
	reads: string[] = [];
}

// Every record that was read and every reason one was refused, so a miss is counted with its cause.
export class EmittedTally {
	hits: int32 = 0;
	misses: HashMap<string, int32> = new HashMap<string, int32>();
}

function emittedFile(dir: string, modPath: string, key: string, ext: string = "e"): string {
	return `${stageTStem(dir, modPath, key)}.${ext}`;
}

function flag(on: boolean): string {
	return on ? "1" : "0";
}

function readsText(reads: string[]): string {
	return reads.join("\n");
}

function headerLines(modPath: string, guard: LoweredGuard): string[] {
	return [EMITTED_MAGIC, `K\t${escapeP(unitModuleKey(modPath))}`, `G\tsource\t${guard.source}`, `G\tconfig\t${escapeP(guard.config)}`, `G\tcompiler\t${escapeP(guard.compiler)}`, `G\tkey\t${guard.key}`];
}

function encodeRecord(m: EmittedToWrite, guard: LoweredGuard): string {
	const lines = headerLines(m.modPath, guard);
	lines.push(`F\t${flag(m.hasDatInit)}${flag(m.hasInit)}${flag(m.hasDeinit)}${flag(m.immortalizes)}`);
	lines.push(`U\t${m.key}`);
	lines.push(`P\t${flag(m.readsRecorded)}\t${loweredTextId(readsText(m.reads))}\t${m.reads.length}`);
	for (const row of m.reads) {
		const cols = row.split("\t");
		if (cols.length != 3) throw new Error(`internal: an emission read of ${m.modPath} has ${cols.length} columns, not 3`);
		lines.push(`R\t${escapeP(cols[0])}\t${escapeP(cols[1])}\t${escapeP(cols[2])}`);
	}
	lines.push(`C\t${hashContent(m.code)}\t${m.code.byteLength}`);
	lines.push(`T\t${loweredTextId(m.code)}`);
	return `${lines.join("\n")}\n`;
}

export function writeEmittedRecords(dir: string, mods: EmittedToWrite[], config: string, compiler: string): string {
	const made = ensureDir(dir);
	if (!made.ok) throw new Error(`internal: the lowered unit directory ${dir} cannot be made`);
	const stamp = flowStart();
	const t0 = performance.now();
	let bytes = 0;
	for (const m of mods) {
		const guard = new LoweredGuard();
		guard.source = loweredSourceDigest(m.rawSource);
		guard.config = config;
		guard.compiler = compiler;
		guard.key = m.key;
		const head = encodeRecord(m, guard);
		publishUnitFile(emittedFile(dir, m.modPath, m.key), m.modPath, `${head}${m.code}`);
		publishUnitFile(emittedFile(dir, m.modPath, m.key, "m"), m.modPath, head);
		bytes += head.length * 2 + m.code.length;
	}
	flowStop("emitted.write", stamp);
	flowTally("emitted.bytes", bytes);
	flowTally("emitted.records", mods.length);
	return `emitted records written: ${mods.length} modules, ${bytes} bytes, ${Math.round(performance.now() - t0)}ms`;
}

function flagsOf(text: string, rec: EmittedRecord): boolean {
	if (text.length != 4) return false;
	for (let i = 0; i < 4; i += 1) if (text.charAt(i) != "0" && text.charAt(i) != "1") return false;
	rec.hasDatInit = text.charAt(0) == "1";
	rec.hasInit = text.charAt(1) == "1";
	rec.hasDeinit = text.charAt(2) == "1";
	rec.immortalizes = text.charAt(3) == "1";
	return true;
}

// A record that is missing, written for another compiler or config, cut short or altered is a reason to emit the module again, never an error.
// With `meta` only the small file beside the text is read: the flags, the unit key and the reads, without the C text.
export function probeEmitted(dir: string, modPath: string, expected: LoweredGuard, meta: boolean = false): EmittedRecord {
	const rec = new EmittedRecord();
	const file = emittedFile(dir, modPath, expected.key, meta ? "m" : "e");
	if (!exists(file)) {
		rec.reason = "no record";
		return rec;
	}
	const read = readFile(file);
	if (!read.ok) {
		rec.reason = "unreadable";
		return rec;
	}
	const text = checkedRowPayload(read.value);
	if (text == null) {
		rec.reason = "payload checksum";
		return rec;
	}
	const want = headerLines(modPath, expected);
	const which = ["format", "module path", "module source", "config", "compiler", "key"];
	let at = 0;
	for (let k = 0; k < want.length; k += 1) {
		const stop = text.indexOf("\n", at);
		const line = stop < 0 ? text.substring(at) : text.substring(at, stop);
		if (line != want[k]) {
			rec.reason = k == 0 && !line.startsWith("MSE") ? "format" : stop < 0 ? "torn" : which[k];
			return rec;
		}
		if (stop < 0) {
			rec.reason = "torn";
			return rec;
		}
		at = stop + 1;
	}
	let sum = "";
	let rows: int32 = 0;
	let flagsSeen = false;
	let inlineSeen = false;
	let readsSeen = false;
	let hashSeen = false;
	while (at < text.length) {
		const stop = text.indexOf("\n", at);
		if (stop < 0) break;
		const line = text.substring(at, stop);
		at = stop + 1;
		const cols = line.split("\t");
		if (cols[0] == "F" && cols.length == 2 && !flagsSeen) {
			if (!flagsOf(cols[1], rec)) {
				rec.reason = "torn";
				return rec;
			}
			flagsSeen = true;
		} else if (cols[0] == "U" && cols.length == 2 && !inlineSeen) {
			rec.inlineUnit = cols[1];
			inlineSeen = true;
		} else if (cols[0] == "P" && cols.length == 4 && !readsSeen) {
			rec.readsRecorded = cols[1] == "1";
			rec.readsId = cols[2];
			rows = parseInt(cols[3]) as int32;
			readsSeen = true;
		} else if (cols[0] == "C" && cols.length == 3 && !hashSeen) {
			rec.textHash = cols[1];
			rec.textBytes = cols[2];
			hashSeen = true;
		} else if (cols[0] == "R" && cols.length == 4) {
			rec.reads.push(`${unescapeP(cols[1])}\t${unescapeP(cols[2])}\t${unescapeP(cols[3])}`);
		} else if (cols[0] == "T" && cols.length == 2) {
			sum = cols[1];
			break;
		} else {
			rec.reason = "torn";
			return rec;
		}
	}
	if (!flagsSeen || !inlineSeen || !readsSeen || !hashSeen || sum == "" || rec.reads.length != rows || loweredTextId(readsText(rec.reads)) != rec.readsId) {
		rec.reason = "torn";
		return rec;
	}
	rec.textId = sum;
	if (meta) return rec;
	rec.code = text.substring(at);
	if (loweredTextId(rec.code) != sum || hashContent(rec.code) != rec.textHash || `${rec.code.byteLength}` != rec.textBytes) {
		rec.reason = "torn";
		rec.code = "";
	}
	return rec;
}

// The one way a record is read: a refusal is counted under its reason.
export function readEmitted(dir: string, modPath: string, expected: LoweredGuard, tally: EmittedTally, meta: boolean = false): EmittedRecord {
	const rec = probeEmitted(dir, modPath, expected, meta);
	if (rec.reason == "") tally.hits += 1;
	else tally.misses.set(rec.reason, (tally.misses.get(rec.reason) ?? 0) + 1);
	return rec;
}

// Whether a stored record still describes what this build would emit for its module: its unit key is the one asked for
// (the file is found by it) and every read it recorded has the value the facts of this build give now, the way a
// dependency node is green when each dependency it recorded still has its fingerprint. The first read that differs is named.
// A read names its symbol or type by key only; the ones the module's own tree reaches are looked at first, then every one of the build.
let _probeLocalMs: float64 = 0;
let _probeEvalMs: float64 = 0;
let _probeReadMs: float64 = 0;
let _probeTreeMs: float64 = 0;

export class EmitIndex {
	syms: HashMap<string, Symbol[]> = new HashMap<string, Symbol[]>();
	types: HashMap<string, Type[]> = new HashMap<string, Type[]>();
	seenSyms: HashSet<Symbol> = new HashSet<Symbol>();
	seenTypes: HashSet<Type> = new HashSet<Type>();
	decls: HashMap<string, Symbol[]> = new HashMap<string, Symbol[]>();
}

export class LocalIndex {
	ix: EmitIndex = new EmitIndex();
	program: Node;
	tree: string = "";
	constructor(program: Node) {
		this.program = program;
	}
}

export class EmitProbe {
	facts: CEmissionFacts;
	aliveSet: AliveSet;
	isTestBuild: boolean = false;
	isHcr: boolean = false;
	all: EmitIndex = new EmitIndex();
	programs: Node[] = [];
	paths: string[] = [];
	rooted: string[] = [];
	rootedAt: HashMap<string, int32> = new HashMap<string, int32>();
	declWalked: HashSet<int32> = new HashSet<int32>();
	walkedModules: HashSet<int32> = new HashSet<int32>();
	walked: boolean = false;
	symKeys: HashMap<Symbol, string> = new HashMap<Symbol, string>();
	typeKeys: HashMap<Type, string> = new HashMap<Type, string>();
	unkeyable: string[] = [];
	symDigests: HashMap<Symbol, string> = new HashMap<Symbol, string>();
	shapeDigests: HashMap<Type, string> = new HashMap<Type, string>();
	symFrom: HashMap<string, string> = new HashMap<string, string>();
	typeFrom: HashMap<string, string> = new HashMap<string, string>();
	indexing: string = "decl";
	hitSources: HashMap<string, int32> = new HashMap<string, int32>();
	hitsReadingTrees: int32 = 0;
	hits: int32 = 0;
	constructor(facts: CEmissionFacts, aliveSet: AliveSet) {
		this.facts = facts;
		this.aliveSet = aliveSet;
	}
}

// A symbol or type whose key cannot be written is one no read can name, so it is left out of the index. A key is written once for the build: the same symbol is met in the trees of every module that names it.
function symKeyOf(p: EmitProbe, sym: Symbol): string {
	const held = p.symKeys.get(sym);
	if (held != null) return held;
	let key = "";
	try {
		key = emitSymKeyIn(p.facts.moduleNameRoots!, sym);
	} catch (e) {
		key = "";
	}
	if (key.includes(`@${UNKEYABLE}(`)) {
		p.unkeyable.push(key);
		key = "";
	}
	p.symKeys.set(sym, key);
	return key;
}

function typeKeyOf(p: EmitProbe, t: Type): string {
	const held = p.typeKeys.get(t);
	if (held != null) return held;
	let key = "";
	try {
		key = typeKeyIn(p.facts.moduleNameRoots!, t);
	} catch (e) {
		key = "";
	}
	p.typeKeys.set(t, key);
	return key;
}

function indexSym(p: EmitProbe, ix: EmitIndex, sym: Symbol | null): void {
	if (sym == null || ix.seenSyms.has(sym)) return;
	ix.seenSyms.add(sym);
	const key = symKeyOf(p, sym);
	if (key == "") return;
	const held = ix.syms.get(key);
	if (held == null) {
		ix.syms.set(key, [sym]);
		if (ix == p.all) p.symFrom.set(key, p.indexing);
	} else held.push(sym);
}

// The types a record reads the shape of are the ones whose C definition a module's text writes out.
function keysShape(t: Readonly<Type>): boolean {
	return t.kind == TypeKind.Struct || t.kind == TypeKind.Union || t.kind == TypeKind.Enum;
}

function indexType(p: EmitProbe, ix: EmitIndex, t: Type | null): void {
	if (t == null || ix.seenTypes.has(t)) return;
	ix.seenTypes.add(t);
	const key = keysShape(t) ? typeKeyOf(p, t) : "";
	if (key != "") {
		const held = ix.types.get(key);
		if (held == null) {
			ix.types.set(key, [t]);
			if (ix == p.all) p.typeFrom.set(key, p.indexing);
		} else held.push(t);
	}
	indexSym(p, ix, t.sym);
	indexType(p, ix, t.typeInst);
	indexType(p, ix, t.typeExtra);
	indexType(p, ix, t.typeReturn);
	for (const c of t.typeChildren) indexType(p, ix, c);
}

function indexNode(p: EmitProbe, ix: EmitIndex, n: Node): void {
	indexSym(p, ix, n.resolvedSym);
	if (n.paramSyms != null) for (const s of n.paramSyms) indexSym(p, ix, s);
	indexType(p, ix, n.nodeType);
	forEachChild(n, (c: Node): void => { indexNode(p, ix, c); });
}

// The symbols of the declarations a module's program lists at its top level, which are the ones whose aliveness its text reads.
function indexTopLevel(p: EmitProbe, ix: EmitIndex, program: Node): void {
	if (program.kind != NodeKind.Program) return;
	for (const stmt of (program.data as ProgramData).programStmts) {
		let decl: Node | null = stmt;
		if (decl.kind == NodeKind.ExportDecl) decl = (decl.data as ExportDeclData).exportedDecl;
		if (decl != null && decl.kind == NodeKind.DecoratedDecl) decl = (decl.data as DecoratedDeclData).decoratedNode;
		if (decl == null || decl.resolvedSym == null) continue;
		const key = symKeyOf(p, decl.resolvedSym);
		if (key == "") continue;
		const held = ix.decls.get(key);
		if (held == null) ix.decls.set(key, [decl.resolvedSym]);
		else held.push(decl.resolvedSym);
	}
}

// The symbols the facts of this build name: the hook ops, the placed instances, the inline bodies and the dispatch table. The trees are walked per module when a record is asked about, or all at once to check keys in census mode.
export function buildEmitProbe(facts: CEmissionFacts, aliveSet: AliveSet, programs: Node[], paths: string[], isTestBuild: boolean, isHcr: boolean): EmitProbe {
	const p = new EmitProbe(facts, aliveSet);
	p.isTestBuild = isTestBuild;
	p.isHcr = isHcr;
	const roots = facts.moduleNameRoots!;
	p.programs = programs;
	p.paths = paths;
	for (const path of paths) p.rooted.push(rootedModuleKey(roots, path));
	for (let i = 0; i < p.rooted.length; i += 1) p.rootedAt.set(p.rooted[i], i as int32);
	for (const program of programs) indexDeclarations(p, p.all, program);
	p.indexing = "facts";
	for (const s of facts.inlineDecls.keys()) {
		indexSym(p, p.all, s);
		indexNode(p, p.all, facts.inlineDecls.get(s)!);
	}
	if (facts.placedInstances != null) for (const s of facts.placedInstances.keys()) {
		indexSym(p, p.all, s);
		indexSym(p, p.all, facts.placedInstances.get(s));
	}
	if (facts.dispatchOverrides != null) for (const s of facts.dispatchOverrides.keys()) {
		indexSym(p, p.all, s);
		for (const o of facts.dispatchOverrides.get(s)!) indexSym(p, p.all, o);
	}
	if (facts.hookOps != null) for (const k of facts.hookOps.keys()) indexSym(p, p.all, facts.hookOps.get(k));
	if (env.get("MSC_LOWER_EMITTED_PROBE") == "census") {
		p.indexing = "body";
		walkAll(p);
		censusKeys(roots, p.all, p.unkeyable);
	}
	return p;
}

// What every module declares at its top level, by the declaration's symbol and type: the symbols and types another module's text names are mostly these.
function indexDeclarations(p: EmitProbe, ix: EmitIndex, program: Node): void {
	if (program.kind != NodeKind.Program) return;
	for (const stmt of (program.data as ProgramData).programStmts) {
		let decl: Node | null = stmt;
		if (decl.kind == NodeKind.ExportDecl) decl = (decl.data as ExportDeclData).exportedDecl;
		if (decl != null && decl.kind == NodeKind.DecoratedDecl) decl = (decl.data as DecoratedDeclData).decoratedNode;
		if (decl == null) continue;
		indexSym(p, ix, decl.resolvedSym);
		if (decl.resolvedSym != null) indexType(p, ix, decl.resolvedSym.symbolType);
		indexType(p, ix, decl.nodeType);
	}
}

// The module a symbol's key names: the key is `name.disambiguator.rootedModule`, with `@instance type` after it for an instance.
function declaringModule(p: EmitProbe, key: string): int32 {
	const at = key.indexOf("@");
	const base = at < 0 ? key : key.substring(0, at);
	const first = base.indexOf(".");
	if (first < 0) return -1;
	const second = base.indexOf(".", first + 1);
	if (second < 0) return -1;
	return p.rootedAt.get(base.substring(second + 1)) ?? -1;
}

// What a module declares and the members of what it declares, without the bodies of its functions: the symbols another module's text names are mostly these.
function indexMembers(p: EmitProbe, ix: EmitIndex, n: Node): void {
	indexSym(p, ix, n.resolvedSym);
	if (n.paramSyms != null) for (const s of n.paramSyms) indexSym(p, ix, s);
	if (n.kind == NodeKind.FunctionDecl || n.kind == NodeKind.MethodDecl || n.kind == NodeKind.ConstructorDecl || n.kind == NodeKind.PropertyDecl || n.kind == NodeKind.VariableDecl) return;
	forEachChild(n, (c: Node): void => { indexMembers(p, ix, c); });
}

function walkMembers(p: EmitProbe, key: string): boolean {
	const i = declaringModule(p, key);
	if (i < 0 || p.declWalked.has(i)) return false;
	p.declWalked.add(i);
	p.indexing = "members";
	indexMembers(p, p.all, p.programs[i]);
	return true;
}

// The whole tree of the module a key names, walked once, for a symbol its members do not reach (one declared inside a body).
function walkDeclaring(p: EmitProbe, key: string): boolean {
	const i = declaringModule(p, key);
	if (i < 0 || p.walkedModules.has(i)) return false;
	p.walkedModules.add(i);
	p.indexing = "body";
	indexNode(p, p.all, p.programs[i]);
	return true;
}

// The trees of every module, walked once when a read names something no tree of its module and no fact of the build reaches.
function walkAll(p: EmitProbe): void {
	if (p.walked) return;
	p.walked = true;
	const roots = p.facts.moduleNameRoots!;
	for (const program of p.programs) indexNode(p, p.all, program);
}

// Two live symbols or declared types of one build must not share a key with different facts, or a read that names the key names neither.
function censusKeys(roots: Readonly<ModuleNameRoots>, ix: EmitIndex, unkeyable: string[]): void {
	if (unkeyable.length > 0) throw new Error(`internal: ${unkeyable.length} symbols of this build have a key that cannot be written, the first is ${unkeyable[0]}`);
	for (const key of ix.syms.keys()) {
		const ss = ix.syms.get(key)!;
		const first = symReadDigest(roots, ss[0]);
		for (let i = 1; i < ss.length; i += 1) {
			const d = symReadDigest(roots, ss[i]);
			if (d != first) throw new Error(`internal: two symbols of this build share the key ${key} with different facts: ${first} / ${d}`);
		}
	}
	for (const key of ix.types.keys()) {
		const ts = ix.types.get(key)!.filter((t: Type): boolean => t.sym != null && t.kind != TypeKind.EnumLiteral && t.kind != TypeKind.StringLiteral && t.kind != TypeKind.BooleanLiteral && t.kind != TypeKind.NumberLiteral);
		if (ts.length < 2) continue;
		const first = shapeReadDigest(roots, ts[0]);
		for (let i = 1; i < ts.length; i += 1) {
			const d = shapeReadDigest(roots, ts[i]);
			if (d != first) throw new Error(`internal: two types of this build share the key ${key} with different shapes: ${first} / ${d}`);
		}
	}
}

// The digests recorded under one key are the digests of the candidates the key names now, no more and no fewer.
function sameSet(recorded: string[], now: string[]): boolean {
	if (now.length == 0) return false;
	for (const d of recorded) if (!now.includes(d)) return false;
	for (const d of now) if (!recorded.includes(d)) return false;
	return true;
}

function onlyIf(d: string, current: string[]): boolean {
	if (current.length == 0) return false;
	for (const c of current) if (c != d) return false;
	return true;
}

// The name a symbol's key is made from: the part of `name.disambiguator.module` before the dot, after the enum or the `field:` that qualifies it, and the name of a symbol with no module key.
function keyName(key: string): string {
	if (key.startsWith("L:")) {
		const parts = key.split(":");
		return parts.length > 2 ? parts[2] : key;
	}
	const dot = key.indexOf(".");
	const head = dot < 0 ? key : key.substring(0, dot);
	const colon = head.lastIndexOf(":");
	return colon < 0 ? head : head.substring(colon + 1);
}

// The analysed tree a module is emitted from is an input of its text beside every fact it reads: the analysis wrote its copies, moves and releases into the tree.
export function treeDigestOf(local: LocalIndex): string {
	if (local.tree != "") return local.tree;
	const t0 = performance.now();
	local.tree = lowerTreeDigest(local.program);
	_probeTreeMs += performance.now() - t0;
	return local.tree;
}

export function emittedTreeRow(program: Node): string {
	return `tree\t\t${lowerTreeDigest(program)}`;
}

function symDigestOf(p: EmitProbe, s: Symbol): string {
	const held = p.symDigests.get(s);
	if (held != null) return held;
	const d = symReadDigest(p.facts.moduleNameRoots!, s);
	p.symDigests.set(s, d);
	return d;
}

function shapeDigestOf(p: EmitProbe, t: Type): string {
	const held = p.shapeDigests.get(t);
	if (held != null) return held;
	const d = shapeReadDigest(p.facts.moduleNameRoots!, t);
	p.shapeDigests.set(t, d);
	return d;
}

// The module's own tree is walked for the keys nothing else names (a member minted at a use, a compiler procedure, an instance made at a use) and for the keys several symbols share: a node's symbol is keyed only when its name is one a read asks for, and its placed instance goes with it.
function buildLocal(p: EmitProbe, local: LocalIndex, names: HashSet<string>, shapes: string[]): void {
	const t0 = performance.now();
	const placed = p.facts.placedInstances;
	const ix = local.ix;
	const take = (sym: Symbol | null): void => {
		if (sym == null || !names.has(sym.name)) return;
		indexSym(p, ix, sym);
		if (placed != null) indexSym(p, ix, placedInstanceOf(placed, sym));
	};
	const takeType = (t: Type | null): void => {
		if (t == null || ix.seenTypes.has(t)) return;
		ix.seenTypes.add(t);
		if (keysShape(t) && t.typeName != "") {
			for (const w of shapes) {
				if (!w.includes(t.typeName)) continue;
				const key = typeKeyOf(p, t);
				if (key != "") {
					const held = ix.types.get(key);
					if (held == null) ix.types.set(key, [t]);
					else held.push(t);
				}
				break;
			}
		}
		takeType(t.typeInst);
		takeType(t.typeExtra);
		takeType(t.typeReturn);
		for (const c of t.typeChildren) takeType(c);
	};
	const visit = (n: Node): void => {
		take(n.resolvedSym);
		if (n.paramSyms != null) for (const s of n.paramSyms) take(s);
		if (shapes.length > 0) {
			takeType(n.nodeType);
			if (n.resolvedSym != null) takeType(n.resolvedSym.symbolType);
		}
		forEachChild(n, visit);
	};
	visit(local.program);
	for (const key of ix.syms.keys()) if (!p.all.syms.has(key)) {
		p.all.syms.set(key, ix.syms.get(key)!);
		p.symFrom.set(key, "body");
	}
	for (const key of ix.types.keys()) if (!p.all.types.has(key)) {
		p.all.types.set(key, ix.types.get(key)!);
		p.typeFrom.set(key, "body");
	}
	_probeLocalMs += performance.now() - t0;
}

// The candidates a symbol's key names: the module's own tree when it holds one, then what the build's facts and the declaring module's members hold, then the declaring module's whole tree.
function findSyms(p: EmitProbe, local: LocalIndex, key: string): Symbol[] | null {
	const mine = local.ix.syms.get(key);
	if (mine != null) return mine;
	return findGlobalSyms(p, key) ?? (walkDeclaring(p, key) ? p.all.syms.get(key) ?? null : null);
}

function findGlobalSyms(p: EmitProbe, key: string): Symbol[] | null {
	const ss = p.all.syms.get(key);
	if (ss != null) return ss;
	return walkMembers(p, key) ? p.all.syms.get(key) ?? null : null;
}

function findTypes(p: EmitProbe, local: LocalIndex, key: string): Type[] | null {
	return local.ix.types.get(key) ?? p.all.types.get(key) ?? null;
}

// Whether the symbols a key names here differ in the digest of their inline body, so that only the module's own tree tells which one it reached.
function bodiesDiffer(p: EmitProbe, ss: Symbol[]): boolean {
	const f = p.facts;
	let seen = "";
	for (const s of ss) {
		if (f.inlineDecls.get(s) == null) continue;
		const d = f.inlineDigests.get(s) ?? "none";
		if (seen != "" && d != seen) return true;
		seen = d;
	}
	return false;
}

// The values a read could have now, one list per way the read's digest is written (a read kind can be written by more than one site); the read is current when every value of one list is the recorded digest. A key that names nothing of this build has no list.
function currentReads(p: EmitProbe, local: LocalIndex, own: EmitIndex, modulePath: string, kind: string, key: string): string[][] {
	const f = p.facts;
	const roots = f.moduleNameRoots!;
	if (kind == "tree") return [[treeDigestOf(local)]];
	if (kind == "names") return [[`${roots.compiler}|${roots.packages}|${roots.project}`]];
	if (kind == "config") return [[`${f.emitEverywhere}|${f.trimPaths}|${f.preludeUnlowered}|${p.isTestBuild}|${p.isHcr}|${p.aliveSet.computed}`]];
	if (kind == "headerIncludes") return f.headerIncludes == null ? [] : [[headerIncludes(f.headerIncludes, key).join(",")]];
	if (kind == "owner") {
		if (f.hcrModules.size > 0) return [];
		const o = f.genericOwners.get(key);
		if (o == null) return [["none"], ["own"], ["foreign"]];
		return [[o == modulePath ? "self" : "other"]];
	}
	if (kind == "hcr") {
		if (key == "core") return [[f.hcrCoreUnits.has(modulePath) ? "1" : "0"]];
		if (key.startsWith("typeInfo:")) return [[f.hcrTypeInfoOwners.get(key.substring(9)) ?? "none"]];
		return [[f.hcrModules.has(key) ? "1" : "0"], [f.hcrModules.get(key) ?? "none"]];
	}
	if (kind == "typeInfo") {
		const info = f.typeInfos.get(key);
		if (info == null) return [["none"]];
		return [[`${info.cName}|${info.owner == modulePath ? "self" : "other"}`], [`${info.cName}|${info.baseKey}`]];
	}
	if (kind == "typeInfoDemand") {
		const info = f.typeInfos.get(key);
		return info == null ? [] : [[typeInfoDemandDigest(roots, modulePath, info)]];
	}
	if (kind == "typeInfoOwned") {
		const owned: string[] = [];
		for (const info of f.typeInfoOrder) if (info.kind == TypeInfoKind.Object && info.owner == modulePath) owned.push(info.key);
		owned.sort();
		return [[owned.join(",")]];
	}
	if (kind == "hookOp") {
		if (f.hookOps == null) throw new Error("internal: the hook ops are not ready when an emitted record's reads are probed");
		const ops = f.hookOps;
		if (isOpKeyText(key)) return [[emitSymKeyIn(roots, ops.get(key))]];
		const custody = ops.get(opKeyOfTypeKey(key, AttachedOp.AttachedCustody));
		return [[emitSymKeyIn(roots, custody != null ? custody : ops.get(opKeyOfTypeKey(key, AttachedOp.AttachedTrace)))]];
	}
	if (kind == "shape") {
		const found = findTypes(p, local, key);
		if (found == null) return [];
		const ts = found.filter((t: Type): boolean => t.kind != TypeKind.EnumLiteral && t.kind != TypeKind.StringLiteral && t.kind != TypeKind.BooleanLiteral && t.kind != TypeKind.NumberLiteral);
		if (ts.length == 0) return [];
		return [ts.map((t: Type): string => shapeDigestOf(p, t))];
	}
	if (kind == "sym" || kind == "alive" || kind == "overrides" || kind == "inlineCopy" || kind == "placed" || kind == "inlineBody") {
		const ss = findSyms(p, local, key);
		if (ss == null) return [];
		if (kind == "sym") return [ss.map((s: Symbol): string => symDigestOf(p, s))];
		if (kind == "alive") {
			if (!p.aliveSet.computed) return [];
			const mine = own.decls.get(key);
			return [(mine != null ? mine : ss).map((s: Symbol): string => aliveSetHasSym(p.aliveSet, s) ? "1" : "0")];
		}
		if (kind == "overrides") {
			if (f.dispatchOverrides == null) throw new Error("internal: the dispatch table is not ready when an emitted record's reads are probed");
			const d = f.dispatchOverrides;
			return [ss.map((s: Symbol): string => d.get(s) == null ? "none" : "some")];
		}
		if (kind == "inlineBody") {
			const placed = f.placedInstances;
			const bodies = ss.filter((s: Symbol): boolean => f.inlineDecls.get(s) != null && (placed == null ? true : placedInstanceOf(placed, s) == s));
			return bodies.length == 0 ? [] : [bodies.map((s: Symbol): string => f.inlineDigests.get(s) ?? "none")];
		}
		if (kind == "inlineCopy") {
			return [ss.map((s: Symbol): string => {
				const held = f.preludeUnlowered && s.modulePath != modulePath ? f.inlineDecls.get(s) != null : true;
				return `${held ? "1" : "0"}${f.hcrModules.has(s.modulePath) ? "1" : "0"}`;
			})];
		}
		if (kind == "placed") {
			if (f.placedInstances == null) throw new Error("internal: the placed instances are not ready when an emitted record's reads are probed");
			return [ss.map((s: Symbol): string => emitSymKeyIn(roots, placedInstanceOf(f.placedInstances!, s)))];
		}
	}
	throw new Error(`internal: an emitted record's read of kind ${kind} has no evaluator in the probe`);
}

const SYM_READ_KINDS = ["sym", "alive", "overrides", "inlineCopy", "placed", "inlineBody"];

// Where the value a read is compared with came from: `own` the module's own tree, `decl`, `members` and `body` another module's top-level declarations, members or whole tree, `facts` a symbol the build's emission facts hold, `noTree` a table with no symbol in it.
function readSource(p: EmitProbe, local: LocalIndex, own: EmitIndex, kind: string, key: string): string {
	if (kind == "tree") return "own";
	if (kind == "shape") return local.ix.types.has(key) ? "own" : p.typeFrom.get(key) ?? "noTree";
	if (!SYM_READ_KINDS.includes(kind)) return "noTree";
	if ((kind == "alive" && own.decls.has(key)) || local.ix.syms.has(key)) return "own";
	return p.symFrom.get(key) ?? "noTree";
}

// "" when the record is current, else the first read of it that is not, with what the build gives now.
export function emittedHit(p: EmitProbe, rec: EmittedRecord, modulePath: string, program: Node): string {
	if (rec.reason != "") return `record: ${rec.reason}`;
	if (!rec.readsRecorded) return "record: reads were not recorded";
	const local = new LocalIndex(program);
	const own = new EmitIndex();
	const tEval = performance.now();
	let treeRead = false;
	for (const row of rec.reads) if (row.startsWith("tree\t")) treeRead = true;
	if (!treeRead) return "record: no read of the tree";
	const groups: string[][] = [];
	const recordedOf: string[][] = [];
	let at = 0;
	while (at < rec.reads.length) {
		const first = rec.reads[at].split("\t");
		const recorded: string[] = [];
		let stop = at;
		while (stop < rec.reads.length) {
			const cols = rec.reads[stop].split("\t");
			if (cols[0] != first[0] || cols[1] != first[1]) break;
			if (!recorded.includes(cols[2])) recorded.push(cols[2]);
			stop += 1;
		}
		at = stop;
		groups.push(first);
		recordedOf.push(recorded);
	}
	const names = new HashSet<string>();
	const shapes: string[] = [];
	let ownIndexed = false;
	for (const g of groups) {
		const kind = g[0];
		if (kind == "alive" && !ownIndexed) {
			indexTopLevel(p, own, program);
			ownIndexed = true;
		}
		if (kind == "shape") {
			if (p.all.types.get(g[1]) == null) shapes.push(g[1]);
		} else if (SYM_READ_KINDS.includes(kind)) {
			const ss = findGlobalSyms(p, g[1]);
			if (ss == null || (kind == "inlineBody" && bodiesDiffer(p, ss))) names.add(keyName(g[1]));
		}
	}
	if (names.size > 0 || shapes.length > 0) buildLocal(p, local, names, shapes);
	const sources: string[] = [];
	for (let gi = 0; gi < groups.length; gi += 1) {
		const first = groups[gi];
		const recorded = recordedOf[gi];
		if (first[1].includes(`@${UNKEYABLE}(`)) return `${first[0]} ${first[1]}: the key could not be written`;
		const lists = currentReads(p, local, own, modulePath, first[0], first[1]);
		let green = false;
		if (lists.length == 1) green = sameSet(recorded, lists[0]);
		else if (lists.length > 1) {
			green = true;
			for (const d of recorded) {
				let found = false;
				for (const list of lists) if (onlyIf(d, list)) found = true;
				if (!found) green = false;
			}
		}
		if (!green) {
			_probeEvalMs += performance.now() - tEval;
			return `${first[0]} ${first[1]}: recorded ${recorded.join(" / ")}, now ${lists.length == 0 ? "unresolved" : lists.map((l: string[]): string => l.join(" / ")).join(" or ")}`;
		}
		sources.push(`${first[0]} ${readSource(p, local, own, first[0], first[1])}`);
	}
	_probeEvalMs += performance.now() - tEval;
	p.hits += 1;
	let readsTree = false;
	for (const s of sources) {
		p.hitSources.set(s, (p.hitSources.get(s) ?? 0) + 1);
		if (!s.endsWith(" noTree")) readsTree = true;
	}
	if (readsTree) p.hitsReadingTrees += 1;
	return "";
}

// The reads of the green records by read kind and source of the value each was compared with.
export function hitSourcesLine(p: EmitProbe): string {
	const parts: string[] = [];
	for (const s of p.hitSources.keys()) parts.push(`${s} ${p.hitSources.get(s)}`);
	parts.sort();
	return `emitted reuse reads: ${p.hitsReadingTrees} of ${p.hits} green records compared a read with a value found in a tree; by read kind and source: ${parts.join(", ")}`;
}

// With MSC_LOWER_EMITTED_PROBE=1 a build that writes records first asks, for each module, whether the record the last build wrote still holds and prints the answer.
export function emittedProbeOn(): boolean {
	return env.get("MSC_LOWER_EMITTED_PROBE") == "1";
}

// With MSC_LOWER_EMITTED_REUSE=1 a build with the records on takes the stored text of a module whose record is current instead of emitting it. Off by default: the probe costs more than the emission it skips.
export function emittedReuseOn(): boolean {
	return env.get("MSC_LOWER_EMITTED_REUSE") == "1";
}

export class EmittedReuse {
	lines: string[] = [];
	records: HashMap<string, EmittedRecord> = new HashMap<string, EmittedRecord>();
	misses: HashMap<string, int32> = new HashMap<string, int32>();
}

// One line per module: `emitted probe <path>: green`, or `red` and the first read that differs or the reason the record is no record.
// A module whose unit key moved has no record under the new key; the record the last build left for it is still asked about its reads, and the line says the key moved.
// With `take` the record of a module that is green is kept for the build to use in place of emitting the module, without its text (`takeEmittedText` reads it); a build that met a key it could not write takes none.
export function probeEmittedRecords(dir: string, mods: EmittedToWrite[], p: EmitProbe, config: string, compiler: string, take: boolean): EmittedReuse {
	const out = new EmittedReuse();
	const tally = new EmittedTally();
	const names = readDir(dir);
	for (const m of mods) {
		const guard = new LoweredGuard();
		guard.source = loweredSourceDigest(m.rawSource);
		guard.config = config;
		guard.compiler = compiler;
		guard.key = m.key;
		const tRead = performance.now();
		let rec = readEmitted(dir, m.modPath, guard, tally, true);
		let moved = "";
		if (rec.reason == "no record") {
			const prefix = `${hashContent(unitModuleKey(m.modPath))}.`;
			for (const name of names) {
				if (!name.startsWith(prefix) || !name.endsWith(".m")) continue;
				const text = readFile(`${dir}/${name}`);
				const sealed = text.ok ? checkedRowPayload(text.value) : null;
				if (sealed == null) continue;
				const header = sealed.split("\n");
				if (header.length < 6 || !header[5].startsWith("G\tkey\t")) continue;
				guard.key = header[5].substring(6);
				rec = probeEmitted(dir, m.modPath, guard, true);
				moved = "moved";
				break;
			}
		}
		_probeReadMs += performance.now() - tRead;
		const why = emittedHit(p, rec, m.modPath, m.program);
		out.lines.push(moved != "" ? `emitted probe ${m.modPath}: red unit key moved; reads ${why == "" ? "green" : why}` : `emitted probe ${m.modPath}: ${why == "" ? "green" : `red ${why}`}`);
		if (why != "" || moved != "") {
			const reason = moved != "" ? "unit key moved" : why.startsWith("record:") ? why : why.split(" ")[0];
			out.misses.set(reason, (out.misses.get(reason) ?? 0) + 1);
			continue;
		}
		if (!take) continue;
		out.records.set(m.modPath, rec);
	}
	if (p.unkeyable.length > 0) out.records = new HashMap<string, EmittedRecord>();
	flowAddMs("emitted.probe.read", _probeReadMs);
	flowAddMs("emitted.probe.local", _probeLocalMs);
	flowAddMs("emitted.probe.eval", _probeEvalMs);
	flowAddMs("emitted.probe.tree", _probeTreeMs);
	return out;
}

// Reads the C text of a green record taken by its meta into `rec.code`: "" when it is there and is the text the meta names, else why not.
export function takeEmittedText(dir: string, m: EmittedToWrite, config: string, compiler: string, rec: EmittedRecord): string {
	const guard = new LoweredGuard();
	guard.source = loweredSourceDigest(m.rawSource);
	guard.config = config;
	guard.compiler = compiler;
	guard.key = m.key;
	const whole = probeEmitted(dir, m.modPath, guard, false);
	if (whole.reason != "") return `record: ${whole.reason}`;
	if (whole.textId != rec.textId || whole.readsId != rec.readsId) return "record: text and meta differ";
	rec.code = whole.code;
	return "";
}
