import { ensureDir, readFile, exists, readDir } from "std/fs";
import { hashContent } from "../../utils/contentHash";
import { escapeP, unescapeP } from "../../checker/rowCodec";
import { checkedRowPayload } from "../../checker/stdUnit";
import { LoweredGuard, loweredTextId, loweredSourceDigest, stageTStem, publishUnitFile, unitModuleKey } from "./lowered";
import { Node, Symbol, Type, TypeKind, AttachedOp } from "../../ast/node";
import { rootedModuleKey } from "../../codegen/c/names";
import { forEachChild } from "../../ast/visitor";
import { env } from "std/process";
import { emitStoreOn, CEmissionFacts, AliveSet, aliveSetHasSym } from "../../codegen/c/context";
import { lowerTreeDigest } from "./lowerReads";
import { emitSymKeyIn, symReadDigest, shapeReadDigest, typeInfoDemandDigest, typeKeyIn, opKeyOfTypeKey, isOpKeyText, UNKEYABLE } from "../../codegen/c/types";
import { headerIncludes } from "../../module/cimport/emit";
import { placedInstanceOf } from "../../checker/instantiate";
import { TypeInfoKind } from "../../codegen/c/context";
import { flowStart, flowStop, flowTally, flowAddMs } from "../flows";

// A module's emitted C beside its lowered unit: the text, its digest, its content hash and byte length (which name its object), the five init flags the dispatcher reads, the unit key it was emitted from and the emission reads that text took.
// The inline bodies other modules copy stay in the unit of the same key, which a later reader decodes on demand.
const EMITTED_MAGIC = "MSE3";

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
	testsErrorFlag: boolean = false;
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
	testsErrorFlag: boolean = false;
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
	lines.push(`F\t${flag(m.hasDatInit)}${flag(m.hasInit)}${flag(m.hasDeinit)}${flag(m.immortalizes)}${flag(m.testsErrorFlag)}`);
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
	if (text.length != 5) return false;
	for (let i = 0; i < 5; i += 1) if (text.charAt(i) != "0" && text.charAt(i) != "1") return false;
	rec.hasDatInit = text.charAt(0) == "1";
	rec.hasInit = text.charAt(1) == "1";
	rec.hasDeinit = text.charAt(2) == "1";
	rec.immortalizes = text.charAt(3) == "1";
	rec.testsErrorFlag = text.charAt(4) == "1";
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
	if (!flagsSeen || !inlineSeen || !readsSeen || !hashSeen || sum == "" || rec.reads.length != rows) {
		rec.reason = "torn";
		return rec;
	}
	rec.textId = sum;
	if (meta) return rec;
	rec.code = text.substring(at);
	if (`${rec.code.byteLength}` != rec.textBytes) {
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
// A read names a symbol by key, and the key names the module that declares or minted it: the value is looked up among that
// module's own symbols as this build holds them, the ones its stored unit decoded when the module is reused, its tree when
// it was analysed in this build. A reused module's tree is read only by the oracle.
let _probeTableMs: float64 = 0;
let _probeEvalMs: float64 = 0;
let _probeReadMs: float64 = 0;
let _probeTreeMs: float64 = 0;

export class EmitProbe {
	facts: CEmissionFacts;
	aliveSet: AliveSet;
	isTestBuild: boolean = false;
	isHcr: boolean = false;
	verify: boolean = false;
	census: boolean = false;
	programs: Node[] = [];
	paths: string[] = [];
	rooted: string[] = [];
	rootedAt: HashMap<string, int32> = new HashMap<string, int32>();
	pathAt: HashMap<string, int32> = new HashMap<string, int32>();
	reused: HashSet<string> = new HashSet<string>();
	unitSyms: HashMap<string, Symbol[]> = new HashMap<string, Symbol[]>();
	unitTypes: HashMap<string, Type[]> = new HashMap<string, Type[]>();
	unitTrees: HashMap<string, string> = new HashMap<string, string>();
	symKeys: HashMap<Symbol, string> = new HashMap<Symbol, string>();
	typeKeys: HashMap<Type, string> = new HashMap<Type, string>();
	unkeyable: string[] = [];
	symDigests: HashMap<Symbol, string> = new HashMap<Symbol, string>();
	shapeDigests: HashMap<Type, string> = new HashMap<Type, string>();
	syms: HashMap<string, Symbol[]> = new HashMap<string, Symbol[]>();
	symFrom: HashMap<string, string> = new HashMap<string, string>();
	tabledSyms: HashSet<Symbol> = new HashSet<Symbol>();
	types: HashMap<string, Type[]> = new HashMap<string, Type[]>();
	tabledTypes: HashSet<Type> = new HashSet<Type>();
	needNames: HashMap<int32, HashSet<string>> = new HashMap<int32, HashSet<string>>();
	needOwn: HashMap<int32, HashSet<string>> = new HashMap<int32, HashSet<string>>();
	inlineFrom: HashMap<int32, HashSet<int32>> = new HashMap<int32, HashSet<int32>>();
	ownSyms: HashMap<int32, HashMap<string, Symbol[]>> = new HashMap<int32, HashMap<string, Symbol[]>>();
	needShapes: HashSet<string> = new HashSet<string>();
	tabled: HashSet<int32> = new HashSet<int32>();
	shapesTabled: boolean = false;
	freshSyms: HashMap<int32, Symbol[]> = new HashMap<int32, Symbol[]>();
	freshTypes: HashMap<int32, Type[]> = new HashMap<int32, Type[]>();
	answers: HashMap<string, string[][]> = new HashMap<string, string[][]>();
	treesWalked: string[] = [];
	treeFree: string[] = [];
	hitSources: HashMap<string, int32> = new HashMap<string, int32>();
	hitsReadingTrees: int32 = 0;
	hits: int32 = 0;
	constructor(facts: CEmissionFacts, aliveSet: AliveSet) {
		this.facts = facts;
		this.aliveSet = aliveSet;
	}
}

// A symbol or type whose key cannot be written is one no read can name, so it is left out of the tables. A key is written once for the build: the same symbol is held by the units of every module that names it.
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

// The types a record reads the shape of are the ones whose C definition a module's text writes out.
function keysShape(t: Readonly<Type>): boolean {
	return t.kind == TypeKind.Struct || t.kind == TypeKind.Union || t.kind == TypeKind.Enum;
}

export function buildEmitProbe(facts: CEmissionFacts, aliveSet: AliveSet, programs: Node[], paths: string[], isTestBuild: boolean, isHcr: boolean): EmitProbe {
	const p = new EmitProbe(facts, aliveSet);
	p.isTestBuild = isTestBuild;
	p.isHcr = isHcr;
	p.census = env.get("MSC_LOWER_EMITTED_PROBE") == "census";
	const roots = facts.moduleNameRoots!;
	p.programs = programs;
	p.paths = paths;
	for (const path of paths) p.rooted.push(rootedModuleKey(roots, path));
	for (let i = 0; i < p.rooted.length; i += 1) {
		p.rootedAt.set(p.rooted[i], i as int32);
		p.pathAt.set(paths[i], i as int32);
	}
	return p;
}

// What a reused module's stored unit holds stands for its tree: its decoded symbols and types, and the digest of its analysed tree with the raise verdicts written into it after analysis (`unitTree`).
export function standOnUnit(p: EmitProbe, modPath: string, syms: Symbol[], types: Type[]): void {
	p.reused.add(modPath);
	p.unitSyms.set(modPath, syms);
	p.unitTypes.set(modPath, types);
}

// The module a symbol's key names: the minter after `#` for an instance (`base@type#minter`), else the module of `name.disambiguator.rootedModule`.
function keyModule(p: EmitProbe, key: string): int32 {
	const at = key.indexOf("@");
	if (at >= 0) {
		const minter = key.lastIndexOf("#");
		if (minter > at) return p.rootedAt.get(key.substring(minter + 1)) ?? -1;
	}
	const base = at < 0 ? key : key.substring(0, at);
	const first = base.indexOf(".");
	if (first < 0) return -1;
	const second = base.indexOf(".", first + 1);
	if (second < 0) return -1;
	return p.rootedAt.get(base.substring(second + 1)) ?? -1;
}

// The symbols and the declared types a tree analysed in this build names; a reused module is never walked here.
function freshWalk(p: EmitProbe, i: int32): void {
	if (p.freshSyms.has(i)) return;
	const path = p.paths[i];
	if (p.reused.has(path)) throw new Error(`internal: the emitted-record probe was about to walk the tree of ${path}, which is reused from its stored unit`);
	p.treesWalked.push(path);
	const syms: Symbol[] = [];
	const types: Type[] = [];
	const seenS = new HashSet<Symbol>();
	const seenT = new HashSet<Type>();
	const sym = (s: Symbol | null): void => {
		if (s == null || seenS.has(s)) return;
		seenS.add(s);
		syms.push(s);
	};
	const type = (t: Type | null): void => {
		if (t == null || seenT.has(t)) return;
		seenT.add(t);
		types.push(t);
		sym(t.sym);
		type(t.typeInst);
		type(t.typeExtra);
		type(t.typeReturn);
		for (const c of t.typeChildren) type(c);
	};
	const visit = (n: Node): void => {
		sym(n.resolvedSym);
		if (n.paramSyms != null) for (const s of n.paramSyms) sym(s);
		type(n.nodeType);
		if (n.resolvedSym != null) type(n.resolvedSym.symbolType);
		forEachChild(n, visit);
	};
	visit(p.programs[i]);
	p.freshSyms.set(i, syms);
	p.freshTypes.set(i, types);
}

// The symbols of one module under each key that names that module, among the names some record asks for (every name in census mode).
function tableModule(p: EmitProbe, i: int32): void {
	if (p.tabled.has(i)) return;
	p.tabled.add(i);
	const names = p.census ? null : p.needNames.get(i);
	if (!p.census && names == null) return;
	const t0 = performance.now();
	const path = p.paths[i];
	let list = p.unitSyms.get(path);
	let from = "unit";
	if (list == null) {
		freshWalk(p, i);
		list = p.freshSyms.get(i)!;
		from = "fresh";
	}
	for (const s of list) {
		if (p.tabledSyms.has(s) || (names != null && !names.has(s.name))) continue;
		const key = symKeyOf(p, s);
		if (key == "" || keyModule(p, key) != i) continue;
		p.tabledSyms.add(s);
		const held = p.syms.get(key);
		if (held == null) {
			p.syms.set(key, [s]);
			p.symFrom.set(key, from);
		} else held.push(s);
	}
	_probeTableMs += performance.now() - t0;
}

function symbolsHeldBy(p: EmitProbe, i: int32): Symbol[] {
	const list = p.unitSyms.get(p.paths[i]);
	if (list != null) return list;
	freshWalk(p, i);
	return p.freshSyms.get(i)!;
}

// The symbols a key can name for one reading module when the module the key names holds none (a key with no module, `L:`; an enum member the declaring unit keeps no symbol for): among the symbols its own unit or fresh tree names, and those of the modules whose inline bodies it copies, as its text did.
function tableOwn(p: EmitProbe, i: int32): HashMap<string, Symbol[]> {
	const held = p.ownSyms.get(i);
	if (held != null) return held;
	const table = new HashMap<string, Symbol[]>();
	p.ownSyms.set(i, table);
	const names = p.needOwn.get(i);
	if (names == null) return table;
	const t0 = performance.now();
	const holders: int32[] = [i];
	const copied = p.inlineFrom.get(i);
	if (copied != null) for (const m of copied) if (m != i) holders.push(m);
	const seen = new HashSet<Symbol>();
	for (const h of holders) {
		for (const s of symbolsHeldBy(p, h)) {
			if (seen.has(s) || !names.has(s.name)) continue;
			seen.add(s);
			const key = symKeyOf(p, s);
			if (key == "") continue;
			const at = table.get(key);
			if (at == null) table.set(key, [s]);
			else at.push(s);
		}
	}
	_probeTableMs += performance.now() - t0;
	return table;
}

// The struct, union and enum types every module's unit or fresh tree holds, under the keys some record reads the shape of (every key in census mode).
function tableShapes(p: EmitProbe): void {
	if (p.shapesTabled) return;
	p.shapesTabled = true;
	if (!p.census && p.needShapes.size == 0) return;
	const t0 = performance.now();
	for (let i = 0; i < p.paths.length; i += 1) {
		let list = p.unitTypes.get(p.paths[i]);
		if (list == null) {
			freshWalk(p, i as int32);
			list = p.freshTypes.get(i as int32)!;
		}
		for (const t of list) {
			if (p.tabledTypes.has(t) || !keysShape(t)) continue;
			p.tabledTypes.add(t);
			const key = typeKeyOf(p, t);
			if (key == "" || (!p.census && !p.needShapes.has(key))) continue;
			const held = p.types.get(key);
			if (held == null) p.types.set(key, [t]);
			else held.push(t);
		}
	}
	_probeTableMs += performance.now() - t0;
}

// Two symbols or declared types of one build must not share a key with different facts, or a read that names the key names neither.
function censusKeys(p: EmitProbe): void {
	const roots = p.facts.moduleNameRoots!;
	for (let i = 0; i < p.paths.length; i += 1) tableModule(p, i as int32);
	tableShapes(p);
	if (p.unkeyable.length > 0) throw new Error(`internal: ${p.unkeyable.length} symbols of this build have a key that cannot be written, the first is ${p.unkeyable[0]}`);
	for (const key of p.syms.keys()) {
		const ss = p.syms.get(key)!;
		const first = symReadDigest(roots, ss[0]);
		for (let i = 1; i < ss.length; i += 1) {
			const d = symReadDigest(roots, ss[i]);
			if (d != first) throw new Error(`internal: two symbols of this build share the key ${key} with different facts: ${first} / ${d}`);
		}
	}
	for (const key of p.types.keys()) {
		const ts = p.types.get(key)!.filter((t: Type): boolean => t.sym != null);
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
function liveTreeDigest(p: EmitProbe, modulePath: string, program: Node): string {
	const t0 = performance.now();
	if (!p.treesWalked.includes(modulePath)) p.treesWalked.push(modulePath);
	const d = lowerTreeDigest(program);
	_probeTreeMs += performance.now() - t0;
	return d;
}

export function emittedTreeRow(program: Node): string {
	return `tree\t\t${lowerTreeDigest(program)}`;
}

// The tree a module is emitted from, named without walking it: the digest of its analysed tree as its unit holds it, then the digest of the raise verdicts the pass after analysis wrote into it.
export function emittedUnitTreeRow(unitTree: string): string {
	return `unitTree\t\t${unitTree}`;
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

function heldByKeyModule(p: EmitProbe, key: string): Symbol[] | null {
	const i = keyModule(p, key);
	if (i < 0) return null;
	tableModule(p, i);
	return p.syms.get(key) ?? null;
}

function symsOf(p: EmitProbe, key: string, reader: int32): Symbol[] | null {
	return heldByKeyModule(p, key) ?? (reader < 0 ? null : tableOwn(p, reader).get(key) ?? null);
}

const MEMO_KINDS = ["sym", "shape", "alive", "overrides", "placed", "inlineBody"];

// The values a read could have now, one list per way the read's digest is written (a read kind can be written by more than one site); the read is current when every value of one list is the recorded digest. A key that names nothing of this build has no list.
function currentReads(p: EmitProbe, modulePath: string, program: Node, kind: string, key: string): string[][] {
	if (!MEMO_KINDS.includes(kind)) return readsNow(p, modulePath, program, kind, key);
	const sharedMemo = `${kind}\t${key}`;
	const held = p.answers.get(sharedMemo);
	if (held != null) return held;
	const readerMemo = `${sharedMemo}\t${modulePath}`;
	const mine = p.answers.get(readerMemo);
	if (mine != null) return mine;
	const now = readsNow(p, modulePath, program, kind, key);
	p.answers.set(kind == "shape" || heldByKeyModule(p, key) != null ? sharedMemo : readerMemo, now);
	return now;
}

function readsNow(p: EmitProbe, modulePath: string, program: Node, kind: string, key: string): string[][] {
	const f = p.facts;
	const roots = f.moduleNameRoots!;
	if (kind == "tree") return [[liveTreeDigest(p, modulePath, program)]];
	if (kind == "unitTree") {
		const u = p.unitTrees.get(modulePath);
		return u == null ? [] : [[u]];
	}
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
		tableShapes(p);
		const found = p.types.get(key);
		if (found == null) return [];
		const ts = found.filter((t: Type): boolean => t.kind != TypeKind.EnumLiteral && t.kind != TypeKind.StringLiteral && t.kind != TypeKind.BooleanLiteral && t.kind != TypeKind.NumberLiteral);
		if (ts.length == 0) return [];
		return [ts.map((t: Type): string => shapeDigestOf(p, t))];
	}
	if (SYM_READ_KINDS.includes(kind)) {
		const ss = symsOf(p, key, p.pathAt.get(modulePath) ?? -1);
		if (ss == null) return [];
		if (kind == "sym") return [ss.map((s: Symbol): string => symDigestOf(p, s))];
		if (kind == "alive") {
			if (!p.aliveSet.computed) return [];
			return [ss.map((s: Symbol): string => aliveSetHasSym(p.aliveSet, s) ? "1" : "0")];
		}
		if (kind == "overrides") {
			if (f.dispatchOverrides == null) throw new Error("internal: the dispatch table is not ready when an emitted record's reads are probed");
			const d = f.dispatchOverrides;
			return [ss.map((s: Symbol): string => d.get(s) == null ? "none" : "some")];
		}
		if (kind == "inlineBody") {
			const placed = f.placedInstances;
			const bodies = ss.filter((s: Symbol): boolean => (f.inlineDecls.get(s) != null || f.inlineHeld.has(s)) && (placed == null ? true : placedInstanceOf(placed, s) == s));
			return bodies.length == 0 ? [] : [bodies.map((s: Symbol): string => f.inlineDigests.get(s) ?? "none")];
		}
		if (kind == "inlineCopy") {
			return [ss.map((s: Symbol): string => {
				const held = f.preludeUnlowered && s.modulePath != modulePath ? f.inlineDecls.get(s) != null || f.inlineHeld.has(s) : true;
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

// Where the value a read is compared with came from: `tree` the module's own tree walked, `unit` the stored unit of the reused module the key names, `fresh` the tree of the module the key names when it was analysed in this build, `reader` the symbols the reading module's own unit or tree holds, `types` the types of every unit and fresh tree, `noTree` a table with no symbol in it.
function readSource(p: EmitProbe, kind: string, key: string): string {
	if (kind == "tree") return "tree";
	if (kind == "unitTree") return "unit";
	if (kind == "shape") return "types";
	if (!SYM_READ_KINDS.includes(kind)) return "noTree";
	return p.symFrom.get(key) ?? "reader";
}

function groupReads(rec: EmittedRecord, groups: string[][], recordedOf: string[][]): void {
	let first: string[] = [];
	let recorded: string[] = [];
	for (const row of rec.reads) {
		const cols = row.split("\t");
		if (groups.length == 0 || cols[0] != first[0] || cols[1] != first[1]) {
			first = cols;
			recorded = [];
			groups.push(first);
			recordedOf.push(recorded);
		}
		if (!recorded.includes(cols[2])) recorded.push(cols[2]);
	}
}

// The names and shapes the reads of one record ask for, so each module's symbols are keyed only for the names asked of it.
function noteNeeds(p: EmitProbe, rec: EmittedRecord, reader: int32): void {
	if (rec.reason != "") return;
	for (const row of rec.reads) {
		const tab = row.indexOf("\t");
		const kind = row.substring(0, tab);
		const key = row.substring(tab + 1, row.indexOf("\t", tab + 1));
		if (kind == "shape") p.needShapes.add(key);
		else if (SYM_READ_KINDS.includes(kind)) {
			const i = keyModule(p, key);
			if (kind == "inlineBody" && i >= 0 && reader >= 0) {
				let from = p.inlineFrom.get(reader);
				if (from == null) {
					from = new HashSet<int32>();
					p.inlineFrom.set(reader, from);
				}
				from.add(i);
			}
			const name = keyName(key);
			if (i >= 0) {
				let names = p.needNames.get(i);
				if (names == null) {
					names = new HashSet<string>();
					p.needNames.set(i, names);
				}
				names.add(name);
			}
			if (reader < 0) continue;
			let own = p.needOwn.get(reader);
			if (own == null) {
				own = new HashSet<string>();
				p.needOwn.set(reader, own);
			}
			own.add(name);
		}
	}
}

function staleRead(first: string[], recorded: string[], lists: string[][]): string {
	return `${first[0]} ${first[1]}: recorded ${recorded.join(" / ")}, now ${lists.length == 0 ? "unresolved" : lists.map((l: string[]): string => l.join(" / ")).join(" or ")}`;
}

// "" when the record is current, else the first read of it that is not, with what the build gives now.
// A record that names the unit its module's tree came from is decided by it, and its tree is read only by the oracle, which fails loud when the unit stands and the tree does not.
export function emittedHit(p: EmitProbe, rec: EmittedRecord, modulePath: string, program: Node): string {
	if (rec.reason != "") return `record: ${rec.reason}`;
	if (!rec.readsRecorded) return "record: reads were not recorded";
	const tEval = performance.now();
	const groups: string[][] = [];
	const recordedOf: string[][] = [];
	groupReads(rec, groups, recordedOf);
	let treeRead = false;
	let byUnit = false;
	for (const g of groups) {
		if (g[0] == "tree") treeRead = true;
		if (g[0] == "unitTree" && p.unitTrees.has(modulePath)) byUnit = true;
	}
	if (!treeRead && !byUnit) return "record: no read of the tree";
	const sources: string[] = [];
	let treeCheck = "";
	let readsTree = false;
	for (let gi = 0; gi < groups.length; gi += 1) {
		const first = groups[gi];
		const recorded = recordedOf[gi];
		if (first[0] == "tree" && byUnit && !p.verify) continue;
		if (first[1].includes(`@${UNKEYABLE}(`)) return `${first[0]} ${first[1]}: the key could not be written`;
		const lists = currentReads(p, modulePath, program, first[0], first[1]);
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
		if (first[0] == "tree" && byUnit) {
			if (!green) treeCheck = staleRead(first, recorded, lists);
			continue;
		}
		if (!green) {
			_probeEvalMs += performance.now() - tEval;
			return staleRead(first, recorded, lists);
		}
		if (first[0] == "tree") readsTree = true;
		sources.push(`${first[0]} ${readSource(p, first[0], first[1])}`);
	}
	if (treeCheck != "") throw new Error(`internal: the emitted record of ${modulePath} stands by its unit tree ${p.unitTrees.get(modulePath)} and its analysed tree differs: ${treeCheck}`);
	_probeEvalMs += performance.now() - tEval;
	p.hits += 1;
	if (!readsTree) p.treeFree.push(modulePath);
	if (readsTree && p.reused.has(modulePath)) p.hitsReadingTrees += 1;
	for (const s of sources) p.hitSources.set(s, (p.hitSources.get(s) ?? 0) + 1);
	return "";
}

// The reads of the green records by read kind and source of the value each was compared with.
export function hitSourcesLine(p: EmitProbe): string {
	const parts: string[] = [];
	for (const s of p.hitSources.keys()) parts.push(`${s} ${p.hitSources.get(s)}`);
	parts.sort();
	return `emitted reuse reads: ${p.hits} green records, ${p.treeFree.length} decided with no tree read, ${p.hitsReadingTrees} read a reused module's tree; trees walked ${p.treesWalked.length}; by read kind and source: ${parts.join(", ")}`;
}

// With MSC_LOWER_EMITTED_PROBE=1 a build that writes records first asks, for each module, whether the record the last build wrote still holds and prints the answer.
export function emittedProbeOn(): boolean {
	return env.get("MSC_LOWER_EMITTED_PROBE") == "1";
}

// With MSC_LOWER_EMITTED_REUSE=1 a build with the records on takes the stored text of a module whose record is current instead of emitting it.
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
	const tRead = performance.now();
	const recs: EmittedRecord[] = [];
	const movedOf: boolean[] = [];
	for (const m of mods) {
		const guard = new LoweredGuard();
		guard.source = loweredSourceDigest(m.rawSource);
		guard.config = config;
		guard.compiler = compiler;
		guard.key = m.key;
		let rec = readEmitted(dir, m.modPath, guard, tally, true);
		let moved = false;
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
				moved = true;
				break;
			}
		}
		recs.push(rec);
		movedOf.push(moved);
		noteNeeds(p, rec, p.pathAt.get(m.modPath) ?? -1);
	}
	_probeReadMs += performance.now() - tRead;
	if (p.census) censusKeys(p);
	for (let k = 0; k < mods.length; k += 1) {
		const m = mods[k];
		const rec = recs[k];
		const why = emittedHit(p, rec, m.modPath, m.program);
		out.lines.push(movedOf[k] ? `emitted probe ${m.modPath}: red unit key moved; reads ${why == "" ? "green" : why}` : `emitted probe ${m.modPath}: ${why == "" ? "green" : `red ${why}`}`);
		if (why != "" || movedOf[k]) {
			const reason = movedOf[k] ? "unit key moved" : why.startsWith("record:") ? why : why.split(" ")[0];
			out.misses.set(reason, (out.misses.get(reason) ?? 0) + 1);
			continue;
		}
		if (!take) continue;
		out.records.set(m.modPath, rec);
	}
	if (p.unkeyable.length > 0) out.records = new HashMap<string, EmittedRecord>();
	flowAddMs("emitted.probe.read", _probeReadMs);
	flowAddMs("emitted.probe.table", _probeTableMs);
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
