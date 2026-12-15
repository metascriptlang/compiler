import { env } from "std/process";
import { Node, NodeKind, Symbol, Type, TypeFlag, TypeKind, InlineFrame } from "../../ast/node";
import { CheckerContext, moduleItemId, mapMintRowPaths, instantiationOf } from "../../checker/context";
import { identName, getIdentId } from "../../checker/idents";
import { wellKnownTypes, isNominalKind, isReadonlyView, isPlainWrapper } from "../../checker/types";
import { RowWriter, RowReader, rowLinksAre, escapeP, unescapeP, startRow, closeOver, emitObjectRows, readObjectRow, linkTypesAndSymbols, linkNodes, materializeNodes, materializeNodesFrom, settleOwnTypes, HomeTable, DefinedNames, ownedSymCount, definedNames, homeDefined, homeSymbols, isCtorVariantMintedAtUse, isKeyedAtHome, copyLinkedSym, copyLinkedType } from "../../checker/rowCodec";
import {
	UnitOut, UnitIn,
	begin, end, putInt, putText, putIntList, putNode,
	row, close, getI32, getCount, getText, getIntList, getNode,
	publishRows, checkedRowPayload,
} from "../../checker/stdUnit";
import { flowStart, flowStop, flowTally } from "../flows";
import { ensureDir, readFile, exists } from "std/fs";
import { hashContent } from "../../utils/contentHash";
import { PublishedOffers } from "../../transform/lowering/iterInline";
import { lowerNodeDigest, lowerReadsOf, lowerSymKey, lowerTypeKey, UNIT_READ_KINDS } from "./lowerReads";
import { takenOverDecl } from "../../transform/util";
import { KeyedOp } from "../../codegen/c/types";
import { buildModuleNameRoots, rootedModuleKey, rootModulePath, portableModulePath, resolvePortableModulePath } from "../../codegen/c/names";
import { isAbsolute } from "std/fs/path";
import { ModuleError, ErrorSeverity } from "../../module/graph";
import { HeldNote, heldNoteMark, heldNotesFrom, maybeMark, duVariantMark, duVariantsFrom } from "../../checker/types";
import { forEachChild } from "../../ast/visitor";
import { ContractClaim, FactClaim, StoragePath, unitDeclSymbols } from "../../analyzer/writeEffects";
import { hookScanMark, hookChangeMark, localGenericCount, checkedInstanceHooks, instanceHookKey } from "../../checker/instantiate";
import { DispatchRegistry, defaultsMark, routineFlagTextMark, routineFlagTextKeysFrom, dispatchRegistryVersion, mintJournalOpen, mintJournalTake } from "../../checker/context";
import { routineFlagMark, hasFlag, hasSymbolKey, symbolKey, SymbolFlag, withLiveConstVerdict } from "../../checker/symbol";
import { ctorVariantRoutines } from "../../checker/ctorRoutine";
import { forwardTablesPending } from "../../checker/resolvePass";
import { linkFlags, linkObjects } from "../../utils/linkState";
import { sha256Hex } from "../../utils/stampDirs";

const LOWERED_MAGIC = "MSLW2";
const LOWERED_T_MAGIC = "MSLT2";
// A unit written after analysis for loading beside modules analysed again: the load unit with the head, tail and analysis rows of a stage-T unit and the contracts its prepare made.
const LOWERED_FULL_MAGIC = "MSLW5";

export function loweredRoundTripOn(): boolean {
	return env.get("MSC_LOWER_ROUNDTRIP") == "1";
}

export class LoweredHomes {
	homes: HomeTable = new HomeTable();
	symClaims: HashMap<Symbol, string> = new HashMap<Symbol, string>();
	typeClaims: HashMap<Type, string> = new HashMap<Type, string>();
	ownSyms: HashMap<string, Symbol[]> = new HashMap<string, Symbol[]>();
	ownTypes: HashMap<string, Type[]> = new HashMap<string, Type[]>();
	refusal: string = "";
	homedLog: string[] | null = null;
	mintedBy: HashMap<Symbol, string> = new HashMap<Symbol, string>();
	keyed: HashMap<string, Symbol> = new HashMap<string, Symbol>();
	symIdentity: HashMap<Symbol, string> = new HashMap<Symbol, string>();
	fnTypesOf: HashMap<string, Type[]> = new HashMap<string, Type[]>();
	fnTypeName: HashMap<Type, string> = new HashMap<Type, string>();
	encodeMs: number = 0;
	decodeMs: number = 0;
	bytes: number = 0;
	modules: number = 0;
	nodes: number = 0;
	syms: number = 0;
	types: number = 0;
	movedSyms: number = 0;
	staged: LoweredStaged[] = [];
	kept: Node[] = [];
	nodeRows: Node[][] = [];
}

function noteSymClaim(reg: LoweredHomes, sym: Symbol, name: string): void {
	const had = reg.symClaims.get(sym);
	reg.symClaims.set(sym, name);
	if (had == name || !name.startsWith("@")) return;
	const owner = name.substring(1, name.lastIndexOf("#"));
	const held = reg.ownSyms.get(owner);
	if (held == null) reg.ownSyms.set(owner, [sym]);
	else held.push(sym);
}

function noteTypeClaim(reg: LoweredHomes, t: Type, name: string): void {
	const had = reg.typeClaims.get(t);
	reg.typeClaims.set(t, name);
	if (had == name || !name.startsWith("@")) return;
	const owner = name.substring(1, name.lastIndexOf("#t"));
	const held = reg.ownTypes.get(owner);
	if (held == null) reg.ownTypes.set(owner, [t]);
	else held.push(t);
}

// The first module to record an op minted its routine: a later module that records the same symbol under its own key only names it.
export function noteMinter(reg: LoweredHomes, sym: Symbol, modPath: string): void {
	if (!reg.mintedBy.has(sym)) reg.mintedBy.set(sym, modPath);
}

export class LoweredPub {
	ops: KeyedOp[] = [];
	diagnostics: ModuleError[] = [];
	asyncHits: int32[] = [];
	offers: PublishedOffers = new PublishedOffers();
	ctxTexts: string[] = [];
	headOps: int32 = 0;
	flagBindings: Symbol[] = [];
	flagSyms: Symbol[] = [];
	tempCounter: int32 = 0;
	reads: string[] = [];
	duVariants: Type[] = [];
	duHead: int32 = 0;
	heldNotes: HeldNote[] = [];
	heldHead: int32 = 0;
	flagTexts: string[] = [];
	textsHead: int32 = 0;
	mints: string[] = [];
	mintsHead: int32 = 0;
	seededNames: string[] = [];
	full: boolean = false;
	contracts: ContractClaim[] = [];
	facts: FactClaim[] = [];
	factGlobals: Symbol[] = [];
	factGlobalFrees: int32[] = [];
	tails: int32[] = [];
	anCtxTexts: string[] = [];
}

// The ends of the head-and-tail part of each list a full unit carries: what lies beyond them is what preparation, settling and analysis added. The marks from TAIL_AN_OPS on end the part before analysis alone, so what analysis added is what lies beyond those.
export const TAIL_OPS = 0;
export const TAIL_MINTS = 1;
export const TAIL_DU = 2;
export const TAIL_HELD = 3;
export const TAIL_TEXTS = 4;
export const TAIL_TEMP = 5;
export const TAIL_AN_OPS = 6;
export const TAIL_AN_MINTS = 7;
export const TAIL_AN_DU = 8;
export const TAIL_AN_HELD = 9;
export const TAIL_AN_TEXTS = 10;
export const TAIL_COUNT = 11;

export class LoweredGuard {
	source: string = "";
	config: string = "";
	compiler: string = "";
	key: string = "";
}

// What the preparation, settling and analysis of one module registered in the tables every module shares, taken around each of those passes, and the flags they added to symbols of other modules that the module's tree names.
export class AnalysisDelta {
	on: boolean = false;
	watched: Symbol[] = [];
	seen: HashSet<Symbol> = new HashSet<Symbol>();
	before: BitSet<SymbolFlag>[] = [];
	duVariants: Type[] = [];
	heldNotes: HeldNote[] = [];
	flagTexts: string[] = [];
	mints: string[] = [];
	moves: string[] = [];
	movedSyms: Symbol[] = [];
	anOps: int32 = 0;
	anMints: int32 = 0;
	anDu: int32 = 0;
	anHeld: int32 = 0;
	anTexts: int32 = 0;
	anCtx: string[] = [];
}

// Where the lists stand when analysis proper starts, after preparation and settling: what lies beyond is what analysis alone added.
export function markAnalysisStart(d: AnalysisDelta, ops: int32, ctx: CheckerContext): void {
	if (!d.on) return;
	d.anOps = ops;
	d.anMints = d.mints.length as int32;
	d.anDu = d.duVariants.length as int32;
	d.anHeld = d.heldNotes.length as int32;
	d.anTexts = d.flagTexts.length as int32;
	d.anCtx = loweredCtxTexts(ctx);
}

export class AnalysisWindow {
	du: int32 = 0;
	held: int32 = 0;
	texts: int32 = 0;
}

function noteWatched(d: AnalysisDelta, modPath: string, n: Node): void {
	const s = n.resolvedSym;
	if (s != null && s.modulePath != modPath && s.modulePath != "" && !d.seen.has(s)) {
		d.seen.add(s);
		d.watched.push(s);
		d.before.push(s.symFlags);
	}
	forEachChild(n, (c: Node): void => noteWatched(d, modPath, c));
}

export function openAnalysisWindow(d: AnalysisDelta, modPath: string, tree: Node | null): AnalysisWindow | null {
	if (!d.on) return null;
	if (tree != null) noteWatched(d, modPath, tree);
	mintJournalOpen();
	const w = new AnalysisWindow();
	w.du = duVariantMark();
	w.held = heldNoteMark();
	w.texts = routineFlagTextMark();
	return w;
}

export function closeAnalysisWindow(d: AnalysisDelta, w: AnalysisWindow | null): void {
	if (w == null) return;
	for (const t of duVariantsFrom(w.du)) d.duVariants.push(t);
	for (const n of heldNotesFrom(w.held)) d.heldNotes.push(n);
	for (const k of routineFlagTextKeysFrom(w.texts)) d.flagTexts.push(k);
	for (const row of mintJournalTake()) d.mints.push(row);
	for (let i = 0; i < d.watched.length; i += 1) {
		const s = d.watched[i];
		if (s.symFlags == d.before[i]) continue;
		const added: int32[] = [];
		for (const f of s.symFlags.toItems()) if (!d.before[i].has(f)) added.push(f as int32);
		d.before[i] = s.symFlags;
		d.moves.push(`${unitModuleKey(s.modulePath)}\t${hasSymbolKey(s) ? symbolKey(s) : lowerSymKey(s)}\t${added.join(",")}`);
		d.movedSyms.push(s);
	}
}

// The flag moves of a module as its unit stores them: a symbol local to another module is named as that module's unit names it, by its claim, because the text key of a local is not a name a unit can look up.
export function movedRows(d: AnalysisDelta, reg: LoweredHomes): string[] {
	const rows: string[] = [];
	for (let i = 0; i < d.moves.length; i += 1) {
		const row = d.moves[i];
		const s = d.movedSyms[i];
		const claim = hasSymbolKey(s) ? null : reg.symClaims.get(s);
		if (claim == null) rows.push(row);
		else rows.push(`${row.substring(0, row.indexOf("\t"))}\t${claim}\t${row.substring(row.lastIndexOf("\t") + 1)}`);
	}
	return rows;
}

// The modules a unit names: those whose claims it takes positions from, and those it names only by key. Each item is a name and the identity a reader depends on, sorted by name: `claimedItems` for what a claim name stands for, `keyedItems` for what a symbol key stands for.
export class LoweredRefs {
	claimed: string[] = [];
	keyed: string[] = [];
	claimedItems: string[][] = [];
	keyedItems: string[][] = [];
}

export class LoweredSnap {
	syms: Symbol[] = [];
	at: int32[] = [];
	state: int32[] = [];
	flags: string[] = [];
	flagItems: SymbolFlag[][] = [];
	mutated: int32[] = [];
	sunk: int32[] = [];
	slot: int32[] = [];
	type: (Type | null)[] = [];
	shapes: Type[] = [];
	shapeKind: int32[] = [];
	shapeFlags: uint32[] = [];
	shapeChildren: Unowned<Type>[][] = [];
	shapeReturn: (Type | null)[] = [];
	shapeExtra: (Type | null)[] = [];
	shapeName: string[] = [];
	shapeOps: (Unowned<Symbol> | null)[][] = [];
	overloads: Symbol[][] = [];
	subclasses: (Type[] | null)[] = [];
}

// What moved on the symbols a unit holds since it was encoded. A flag another module's lowering added is carried as a late row of the unit; any other change refuses the unit.
export class SnapMoves {
	refusal: string = "";
	rows: string[] = [];
}

function listMoved(now: readonly Unowned<Symbol>[], kept: readonly Symbol[]): boolean {
	if (now.length != kept.length) return true;
	for (let k = 0; k < kept.length; k += 1) if (now[k] != kept[k]) return true;
	return false;
}

function typeMoved(snap: LoweredSnap, i: int32): boolean {
	const t = snap.shapes[i];
	if (t.kind as int32 != snap.shapeKind[i] || t.typeFlags as uint32 != snap.shapeFlags[i] || t.typeName != snap.shapeName[i]) return true;
	if (t.typeReturn != snap.shapeReturn[i] || t.typeExtra != snap.shapeExtra[i]) return true;
	const kept = snap.shapeChildren[i];
	if (t.typeChildren.length != kept.length) return true;
	for (let k = 0; k < kept.length; k += 1) if (t.typeChildren[k] != kept[k]) return true;
	const ops = snap.shapeOps[i];
	if (t.attachedOps.length != ops.length) return true;
	for (let k = 0; k < ops.length; k += 1) if (t.attachedOps[k] != ops[k]) return true;
	return false;
}

export function snapMoved(snap: LoweredSnap): SnapMoves {
	const out = new SnapMoves();
	for (let i = 0; i < snap.shapes.length; i += 1) {
		if (typeMoved(snap, i as int32)) {
			out.refusal = `type ${snap.shapes[i].typeName} was written`;
			return out;
		}
	}
	for (let i = 0; i < snap.syms.length; i += 1) {
		const s = snap.syms[i];
		if (s.state as int32 != snap.state[i]) out.refusal = `${s.name} state`;
		else if (s.mutatedParams as int32 != snap.mutated[i]) out.refusal = `${s.name} mutatedParams`;
		else if (s.sunkParams as int32 != snap.sunk[i]) out.refusal = `${s.name} sunkParams`;
		else if (s.duVariantSlot as int32 != snap.slot[i]) out.refusal = `${s.name} duVariantSlot`;
		else if (s.symbolType != snap.type[i]) out.refusal = `${s.name} symbolType`;
		else if (listMoved(s.overloads, snap.overloads[i])) out.refusal = `${s.name} overloads`;
		else if (s.subclasses != null && (snap.subclasses[i] == null || s.subclasses.length != snap.subclasses[i]!.length)) out.refusal = `${s.name} subclasses`;
		else if (s.subclasses == null && snap.subclasses[i] != null) out.refusal = `${s.name} subclasses`;
		if (out.refusal != "") return out;
		const now = s.symFlags.toItems().join(",");
		if (now == snap.flags[i]) continue;
		const held = new HashSet<SymbolFlag>();
		for (const f of s.symFlags.toItems()) held.add(f);
		for (const f of snap.flagItems[i]) {
			if (!held.has(f)) {
				out.refusal = `${s.name} flags ${snap.flags[i]} -> ${now}`;
				return out;
			}
		}
		const added: int32[] = [];
		for (const f of s.symFlags.toItems()) if (!snap.flagItems[i].includes(f)) added.push(f as int32);
		out.rows.push(`Y\t${snap.at[i]}\t${added.join(",")}`);
	}
	return out;
}

// The modules whose claims a unit's text names, from its header rows.
export function unitOwners(text: string): string[] {
	const out: string[] = [];
	let at = 0;
	while (at < text.length) {
		const end = text.indexOf("\n", at);
		const line = text.substring(at, end < 0 ? text.length : end);
		if (line.startsWith("S\t")) out.push(unescapeP(line.split("\t")[1]));
		else if (!line.startsWith("MSLT") && !line.startsWith("K\t") && !line.startsWith("G\t") && !line.startsWith("R\t")) break;
		if (end < 0) break;
		at = end + 1;
	}
	return out;
}

export class LoweredEncoded {
	declPairs: int32[] = [];
	text: string = "";
	claimedSyms: int32[] = [];
	claimedSymNames: string[] = [];
	claimedTypes: int32[] = [];
	claimedTypeNames: string[] = [];
}

// A runtime procedure a pass names is made again by name wherever it is asked for, so each unit holds its own copy and no unit depends on another for it.
function isLocalProc(s: Symbol): boolean {
	return s.modulePath == "" && hasFlag(s, SymbolFlag.CompilerProc);
}

function collectFrames(frames: InlineFrame[], at: HashMap<InlineFrame, int32>, f: InlineFrame | null): void {
	if (f == null || at.has(f)) return;
	collectFrames(frames, at, f.parent);
	at.set(f, frames.length as int32);
	frames.push(f);
}

// Each key a unit defines or names stands for one Symbol in this build: a second Symbol under a key it already holds
// would decode to the first, an identity the cold build does not have.
function refuseSplitKeys(reg: LoweredHomes, modPath: string, syms: Symbol[], owned: int32, names: DefinedNames, claims: Readonly<HashMap<Symbol, string>>): void {
	for (let i = 0; i < names.keys.length; i += 1) holdKey(reg, modPath, names.keys[i], syms[names.syms[i]]);
	for (let i = owned; i < syms.length; i += 1) if (!claims.has(syms[i]) && hasSymbolKey(syms[i])) holdKey(reg, modPath, symbolKey(syms[i]), syms[i]);
}

function holdKey(reg: LoweredHomes, modPath: string, key: string, sym: Symbol): void {
	const held = reg.keyed.get(key);
	if (held == null) reg.keyed.set(key, sym);
	else if (held != sym) throw new Error(`internal: the lowered unit of ${modPath} holds '${sym.name}' under the key ${key}, which another Symbol of this build already holds`);
}

// The module a symbol's key is rooted in: a type parameter's key is its owner's.
function keyOwner(s: Symbol): string {
	return s.typeParamOwner != null ? keyOwner(s.typeParamOwner) : s.modulePath;
}

// The function type of a routine a module defines is named by the routine's key wherever another unit holds it, and the module that defines it writes it as a row of its own.
export function encodeLowered(modPath: string, tree: Node, ctx: CheckerContext, reg: LoweredHomes, pub: LoweredPub | null = null, guard: LoweredGuard | null = null, snap: LoweredSnap | null = null, refs: LoweredRefs | null = null, named: LoweredHomes | null = null): string {
	const own = reg.fnTypesOf.get(modPath);
	if (own != null) for (const t of own) reg.typeClaims.delete(t);
	const ownerKey = unitModuleKey(modPath);
	const mine = named == reg ? reg.ownSyms.get(ownerKey) : null;
	const mineTypes = named == reg ? reg.ownTypes.get(ownerKey) : null;
	const mineNames: string[] = [];
	const mineTypeNames: string[] = [];
	const heldSyms = new HashMap<Symbol, string>();
	const heldTypes = new HashMap<Type, string>();
	const mineNow: Symbol[] = [];
	const mineTypesNow: Type[] = [];
	if (mine != null) for (const sym of mine) {
		const name = reg.symClaims.get(sym);
		if (name == null) continue;
		mineNow.push(sym);
		mineNames.push(name);
		heldSyms.set(sym, name);
		reg.symClaims.delete(sym);
	}
	if (mineTypes != null) for (const t of mineTypes) {
		const name = reg.typeClaims.get(t);
		if (name == null) continue;
		mineTypesNow.push(t);
		mineTypeNames.push(name);
		heldTypes.set(t, name);
		reg.typeClaims.delete(t);
	}
	try {
		return withUnitTypeMemo((): string => encodeLoweredOf(modPath, tree, ctx, reg, pub, guard, snap, refs, named, named == reg ? heldSyms : null, named == reg ? heldTypes : null));
	} finally {
		for (let i = 0; i < mineNow.length; i += 1) reg.symClaims.set(mineNow[i], mineNames[i]);
		for (let i = 0; i < mineTypesNow.length; i += 1) reg.typeClaims.set(mineTypesNow[i], mineTypeNames[i]);
		if (own != null) for (const t of own) {
			const name = reg.fnTypeName.get(t);
			if (name != null) reg.typeClaims.set(t, name);
		}
	}
}

function encodeLoweredOf(modPath: string, tree: Node, ctx: CheckerContext, reg: LoweredHomes, pub: LoweredPub | null, guard: LoweredGuard | null, snap: LoweredSnap | null, refs: LoweredRefs | null, named: LoweredHomes | null, heldSyms: HashMap<Symbol, string> | null, heldTypes: HashMap<Type, string> | null): string {
	const stageT = guard != null && guard.key != "";
	reg.refusal = "";
	const o = new UnitOut();
	const w = o.w;
	w.ownPath = modPath;
	w.lowered = true;
	w.mutableFormIsMemo = (t: Type): boolean => mutableMemo(t, []);
	w.symClaims = reg.symClaims;
	w.typeClaims = reg.typeClaims;
	let fEnc = flowStart();
	w.enqNode(tree);
	if (pub != null) for (const op of pub.ops) w.enqSym(op.sym, false);
	if (pub != null) for (const bodies of pub.offers.bodies) for (const body of bodies) w.enqNode(body);
	if (pub != null) for (const t of pub.duVariants) w.enqType(t);
	if (pub != null) for (const n of pub.heldNotes) {
		w.enqType(n.slot);
		w.enqType(n.held);
	}
	if (pub != null) for (let i = 0; i < pub.flagBindings.length; i += 1) {
		w.enqSym(pub.flagBindings[i], false);
		w.enqSym(pub.flagSyms[i], false);
	}
	if (pub != null) for (const c of pub.contracts) {
		w.enqSym(c.fn, false);
		w.enqSym(c.clone, false);
		for (const h of c.holders) w.enqType(h);
	}
	if (pub != null) for (const c of pub.facts) {
		w.enqSym(c.sym, false);
		for (const h of c.holders) w.enqType(h);
		for (const s of c.paramCalls) w.enqSym(s, false);
		for (const t of c.edgeReads) w.enqType(t);
		for (const t of c.refTargets) w.enqType(t);
		for (const h of c.viewHolders) w.enqType(h);
		for (const path of c.storage) {
			for (const n of path.indexes) w.enqNode(n);
			for (const t of path.types) w.enqType(t);
		}
	}
	if (pub != null) for (const g of pub.factGlobals) w.enqSym(g, false);
	w.closeOver();
	flowStop(stageT ? "enc.t.closeOver" : "enc.a.closeOver", fEnc);
	fEnc = flowStart();
	const frames: InlineFrame[] = [];
	for (const n of w.nodes) collectFrames(frames, w.frameIdx, n.inlineFrame);
	const cache = ctx.table.identCache;
	const owned = w.ownedSymCount();
	const nameTexts: string[] = [];
	for (let i = 0; i < owned; i += 1) nameTexts.push(w.syms[i].nameId > 0 ? identName(cache, w.syms[i].nameId) : "");
	const names = w.definedNames();
	refuseSplitKeys(reg, modPath, w.syms, owned, names, reg.symClaims);
	const clash = reg.homes.homeDefined(names, w.syms, w.types);
	if (clash != "") throw new Error(`internal: lowered tree of ${modPath} defines ${clash}, which another module of this build already defines${holdersOf(reg, clash, w.syms)}`);
	const definedSyms = new HashSet<int32>();
	const definedTypes = new HashSet<int32>();
	for (let i = 0; i < names.keys.length; i += 1) {
		definedSyms.add(names.syms[i]);
		if (names.ownTypes[i] >= 0) definedTypes.add(names.ownTypes[i]);
		if (names.nominalTypes[i] >= 0) definedTypes.add(names.nominalTypes[i]);
	}
	const claimed = new HashSet<int32>();
	for (let i = 0; i < owned; i += 1) if (!definedSyms.has(i as int32)) claimed.add(i as int32);
	const owners = new HashSet<string>();
	const needs = new HashSet<string>();
	const ownerLabels = new HashMap<string, string[]>();
	const ownerItems = new HashMap<string, string[]>();
	const itemsSeen = new HashSet<string>();
	const itemClaim = (owner: string, name: string, identity: string): void => {
		const item = `${name}\u0001${identity}`;
		if (itemsSeen.has(`${owner}\u0001${item}`)) return;
		itemsSeen.add(`${owner}\u0001${item}`);
		const held = ownerItems.get(owner);
		if (held == null) ownerItems.set(owner, [item]);
		else held.push(item);
	};
	const claimedRef = new HashMap<string, string>();
	const keyedRef = new HashMap<string, string>();
	const labelRoom = (owner: string): boolean => (ownerLabels.get(owner)?.length ?? 0) < 8;
	const labelClaim = (owner: string, label: string): void => {
		const held = ownerLabels.get(owner);
		if (held == null) ownerLabels.set(owner, [label]);
		else if (held.length < 8 && !held.includes(label)) held.push(label);
	};
	if (stageT) {
		for (const i of claimed) {
			const s = w.syms[i];
			const minter = reg.mintedBy.get(s);
			if (minter != null && minter != modPath) {
				reg.refusal = `names '${s.name}', which ${minter} lowered`;
				return "";
			}
		}
		for (let i = 0; i < w.syms.length; i += 1) {
			if (isCtorVariantMintedAtUse(w.syms[i])) {
				reg.refusal = `its tree holds the constructor routine '${w.syms[i].name}', which a module that calls it made`;
				return "";
			}
		}
	}
	const keyed = new HashSet<string>();
	if (stageT || refs != null) {
		for (let i = owned; i < w.syms.length; i += 1) {
			const claim = reg.symClaims.get(w.syms[i]);
			if (claim != null) {
				const owner = claim.substring(1, claim.lastIndexOf("#"));
				owners.add(owner);
				labelClaim(owner, `sym ${w.syms[i].name}`);
				if (stageT) itemClaim(owner, claim, claimedSymbolIdentity(w.syms[i]));
				if (refs != null) claimedRef.set(claim, itemSymbolIdentity(reg, w.syms[i]));
			} else if (refs != null) {
				keyed.add(keyOwner(w.syms[i]));
				if (hasSymbolKey(w.syms[i])) keyedRef.set(symbolKey(w.syms[i]), itemSymbolIdentity(reg, w.syms[i]));
			}
		}
		for (let i = 0; i < w.types.length; i += 1) {
			if (isPlainWrapper(w.types[i])) continue;
			const claim = reg.typeClaims.get(w.types[i]);
			if (claim != null && !claim.startsWith("@")) needs.add(claim);
			else if (claim != null) {
				const owner = claim.substring(1, claim.lastIndexOf("#t"));
				owners.add(owner);
				if (labelRoom(owner)) labelClaim(owner, `type k${w.types[i].kind as number} ${lowerTypeKey(w.types[i]).substring(0, 90)}`);
				if (stageT) itemClaim(owner, claim, claimedTypeIdentity(w.types[i]));
				if (refs != null) claimedRef.set(claim, claimedTypeIdentity(w.types[i]));
			}
		}
	}
	flowStop(stageT ? "enc.t.claims" : "enc.a.claims", fEnc);
	fEnc = flowStart();
	o.emitting = true;
	const full = pub != null && pub.full;
	o.lines = [stageT ? LOWERED_T_MAGIC : full ? LOWERED_FULL_MAGIC : LOWERED_MAGIC, `K\t${escapeP(unitModuleKey(modPath))}`];
	if (guard != null) {
		o.lines.push(`G\tsource\t${guard.source}`);
		o.lines.push(`G\tconfig\t${escapeP(guard.config)}`);
		o.lines.push(`G\tcompiler\t${escapeP(guard.compiler)}`);
	}
	if (stageT) {
		o.lines.push(`G\tkey\t${guard!.key}`);
		for (const row of pub!.reads) o.lines.push(`R\t${row}`);
		const sorted: string[] = [];
		for (const owner of owners) sorted.push(owner);
		sorted.sort();
		const sortedNeeds: string[] = [];
		for (const n of needs) sortedNeeds.push(n);
		sortedNeeds.sort();
		for (const n of sortedNeeds) o.lines.push(`W\t${escapeP(n)}`);
		for (const owner of sorted) o.lines.push(`S\t${escapeP(owner)}\t${escapeP((ownerItems.get(owner) ?? []).sort().join("\u001e"))}\t${escapeP((ownerLabels.get(owner) ?? []).join(", "))}`);
	}
	for (let i = 0; i < frames.length; i += 1) {
		const f = frames[i];
		o.lines.push(`F\t${i}\t${escapeP(f.name)}\t${f.parent == null ? -1 : w.frameIdx.get(f.parent!)!}\t${f.callLine}`);
	}
	w.emitObjectRows(o.lines);
	flowStop(stageT ? "enc.t.objects" : "enc.a.objects", fEnc);
	fEnc = flowStart();
	let namedTypes = 0;
	for (const line of o.lines) if (line.startsWith("L\t")) namedTypes += 1;
	const wellKnown = new HashSet<Type>();
	for (const t of wellKnownTypes()) wellKnown.add(t);
	const out = new LoweredEncoded();
	for (let i = 0; i < owned; i += 1) if (!definedSyms.has(i as int32) && !(stageT && isLocalProc(w.syms[i]))) out.claimedSyms.push(i as int32);
	if (stageT) for (let i = 0; i < owned; i += 1) {
		const s = w.syms[i];
		if (s.declNode == null) continue;
		const held = takenOverDecl(s);
		const at = w.idxNode(held != null ? held : s.declNode);
		if (at >= 0) {
			out.declPairs.push(i as int32);
			out.declPairs.push(at);
		} else if (stageT && !definedSyms.has(i as int32) && !isLocalProc(s)) {
			reg.refusal = `symbol '${s.name}' is declared outside its tree`;
			return "";
		}
	}
	const ownedTypes = w.types.length - namedTypes;
	if (refs != null) {
		for (let i = ownedTypes; i < w.types.length; i += 1) {
			const named = w.types[i].sym;
			if (named == null || reg.typeClaims.has(w.types[i])) continue;
			const claim = reg.symClaims.get(named);
			if (claim != null) owners.add(claim.substring(1, claim.lastIndexOf("#")));
			else {
				keyed.add(keyOwner(named));
				if (hasSymbolKey(named)) keyedRef.set(symbolKey(named), itemSymbolIdentity(reg, named));
			}
		}
		for (const n of sortedKeys(claimedRef)) refs.claimedItems.push([n, claimedRef.get(n)!]);
		for (const n of sortedKeys(keyedRef)) refs.keyedItems.push([n, keyedRef.get(n)!]);
		for (const owner of owners) refs.claimed.push(owner);
		refs.claimed.sort();
		for (const owner of keyed) if (owner != "" && !owners.has(owner)) refs.keyed.push(owner);
		refs.keyed.sort();
	}
	const seenTypeNames = new HashMap<string, int32>();
	const seenSymNames = new HashMap<string, int32>();
	const nameHead = `@${unitModuleKey(modPath)}#`;
	for (const i of out.claimedSyms) {
		const held = full && named != null ? (heldSyms != null ? heldSyms.get(w.syms[i]) : named.symClaims.get(w.syms[i])) : null;
		const own = held != null && held.startsWith(nameHead);
		if (own) seedClaimCounter(seenSymNames, held!, nameHead);
		out.claimedSymNames.push(own ? held! : "");
	}
	for (let k = 0; k < out.claimedSyms.length; k += 1) if (out.claimedSymNames[k] == "") out.claimedSymNames[k] = claimNameOf(modPath, w.syms[out.claimedSyms[k]].name, seenSymNames, "", named == reg ? reg.homes.symsByName : null);
	const heldTypeNames: string[] = [];
	for (let i = 0; i < ownedTypes; i += 1) if (!definedTypes.has(i as int32) && !wellKnown.has(w.types[i])) {
		out.claimedTypes.push(i as int32);
		const held = full && named != null ? (heldTypes != null ? heldTypes.get(w.types[i]) ?? named.typeClaims.get(w.types[i]) : named.typeClaims.get(w.types[i])) : null;
		const own = held != null && (!held.startsWith("@") || held.startsWith(`${nameHead}t`));
		if (own && held!.startsWith("@")) seedClaimCounter(seenTypeNames, held!, `${nameHead}t`);
		heldTypeNames.push(own ? held! : "");
	}
	for (let k = 0; k < out.claimedTypes.length; k += 1) {
		const t = w.types[out.claimedTypes[k]];
		const byContent = (): string => `${lowerTypeKey(t)}~${claimedTypeIdentity(t)}`;
		if (isPlainWrapper(t)) out.claimedTypeNames.push(`${PLAIN_WRAPPER_NAME}${byContent()}`);
		else if (heldTypeNames[k] != "") out.claimedTypeNames.push(heldTypeNames[k]);
		else out.claimedTypeNames.push(stageT ? (reg.fnTypeName.get(t) ?? claimNameOf(modPath, byContent(), seenTypeNames, "t")) : claimNameOf(modPath, byContent(), seenTypeNames, "t", named == reg ? reg.homes.typesByName : null));
	}
	o.begin("i");
	o.putTexts(nameTexts);
	o.end();
	o.begin("d");
	o.putInt(names.keys.length);
	o.end();
	for (let i = 0; i < names.keys.length; i += 1) {
		o.begin("D");
		o.putText(names.keys[i]);
		o.putInt(names.syms[i]);
		o.putInt(names.ownTypes[i]);
		o.putInt(names.nominalTypes[i]);
		o.end();
	}
	o.begin("c");
	o.putIntList(out.claimedSyms);
	o.putIntList(out.claimedTypes);
	o.putIntList(out.declPairs);
	o.putTexts(out.claimedTypeNames);
	o.end();
	if (full) {
		o.begin("r");
		o.putTexts(out.claimedSymNames);
		o.end();
	}
	flowStop(stageT ? "enc.t.names" : "enc.a.names", fEnc);
	fEnc = flowStart();
	o.begin("p");
	o.putNode(tree);
	o.end();
	if (stageT) {
		const top = unitDeclSymbols(tree);
		o.begin("j");
		o.putIntList(top[0].map((sym: Symbol): int32 => o.w.idxSym(sym)));
		o.putIntList(top[1].map((sym: Symbol): int32 => o.w.idxSym(sym)));
		o.end();
	}
	flowStop(stageT ? "enc.t.tree" : "enc.a.tree", fEnc);
	fEnc = flowStart();
	if (pub != null) putPub(o, pub);
	if (stageT || full) {
		o.begin("u");
		o.putInt(pub!.headOps);
		o.end();
		o.begin("m");
		o.putInt(pub!.flagBindings.length);
		o.end();
		for (let i = 0; i < pub!.flagBindings.length; i += 1) {
			o.begin("M");
			o.putSym(pub!.flagBindings[i]);
			o.putSym(pub!.flagSyms[i]);
			o.end();
		}
		o.begin("t");
		o.putInt(pub!.tempCounter);
		o.end();
		const duAt: int32[] = [];
		for (const t of pub!.duVariants) duAt.push(w.idxType(t));
		o.begin("v");
		o.putIntList(duAt);
		o.putInt(pub!.duHead);
		o.end();
		const heldAt: int32[] = [];
		for (const n of pub!.heldNotes) {
			heldAt.push(w.idxType(n.slot));
			heldAt.push(w.idxType(n.held));
		}
		o.begin("n");
		o.putIntList(heldAt);
		o.putInt(pub!.heldHead);
		o.end();
		o.begin("f");
		o.putTexts(pub!.flagTexts);
		o.putInt(pub!.textsHead);
		o.end();
		o.begin("k");
		o.putTexts(pub!.mints.map((row: string): string => mapMintRowPaths(row, storedPath)));
		o.putInt(pub!.mintsHead);
		o.end();
	}
	if (full) {
		if (pub!.tails.length != TAIL_COUNT) throw new Error(`internal: the full unit of ${modPath} carries ${pub!.tails.length} tail marks, expected ${TAIL_COUNT}`);
		o.begin("b");
		o.putIntList(pub!.tails);
		o.end();
		o.begin("e");
		o.putInt(pub!.contracts.length);
		o.end();
		for (const c of pub!.contracts) {
			o.begin("C");
			o.putSym(c.fn);
			o.putSym(c.clone);
			o.putIntList(c.params);
			o.putTexts(c.slots);
			o.putInt(c.holders.length);
			for (const h of c.holders) o.putType(h);
			o.end();
		}
		o.begin("x");
		o.putInt(pub!.facts.length);
		o.putIntList(pub!.factGlobals.map((g: Symbol): int32 => claimSymAt(o, g)));
		o.putIntList(pub!.factGlobalFrees);
		o.end();
		for (const c of pub!.facts) {
			o.begin("X");
			o.putInt(claimSymAt(o, c.sym));
			o.putBool(c.construction);
			o.putText(c.digest);
			o.putInt(c.flags);
			o.putInt(c.refParamWrites);
			o.putInt(c.refParamElementWrites);
			o.putTexts(c.slots);
			o.putIntList(claimTypesAt(o, c.holders));
			o.putIntList(c.paramCalls.map((p: Symbol): int32 => claimSymAt(o, p)));
			o.putIntList(claimTypesAt(o, c.edgeReads.map((t: Type): Type | null => t)));
			o.putIntList(claimTypesAt(o, c.refTargets));
			o.putInt(c.retained);
			o.putTexts(c.views);
			o.putIntList(claimTypesAt(o, c.viewHolders));
			o.putInt(c.storage.length);
			o.end();
			for (const path of c.storage) {
				o.begin("Z");
				o.putInt(path.param);
				o.putBool(path.thisFirst);
				o.putTexts(path.steps);
				o.putIntList(path.indexes.map((n: Node | null): int32 => claimNodeAt(o, n)));
				o.putIntList(claimTypesAt(o, path.types));
				o.end();
			}
		}
		o.begin("y");
		o.putTexts(pub!.anCtxTexts);
		o.end();
	}
	o.begin("q");
	o.putTexts(w.itemPaths.map(storedPath));
	o.end();
	o.begin(".");
	o.end();
	if (o.problem != "") throw new Error(`internal: lowered tree of ${modPath} cannot be written: ${o.problem}`);
	flowStop(stageT ? "enc.t.pub" : "enc.a.pub", fEnc);
	fEnc = flowStart();
	for (let k = 0; k < out.claimedSyms.length; k += 1) {
		const i = out.claimedSyms[k];
		const name = out.claimedSymNames[k];
		noteSymClaim(reg, w.syms[i], name);
		if (!reg.homes.homeSym(name, w.syms[i])) throw new Error(`internal: lowered tree of ${modPath} claims ${name} twice`);
	}
	for (let k = 0; k < out.claimedTypes.length; k += 1) {
		const i = out.claimedTypes[k];
		const name = out.claimedTypeNames[k];
		if (name.startsWith(PLAIN_WRAPPER_NAME)) {
			if (!reg.homes.typesByName.has(name)) reg.homes.typesByName.set(name, w.types[i]);
			continue;
		}
		if (!name.startsWith("@")) {
			reg.homes.typesByName.set(name, w.types[i]);
			continue;
		}
		noteTypeClaim(reg, w.types[i], name);
		if (!reg.homes.homeType(name, w.types[i])) throw new Error(`internal: lowered tree of ${modPath} claims ${name} twice`);
	}
	reg.nodes += w.nodes.length;
	reg.syms += w.syms.length;
	reg.types += w.types.length;
	if (snap != null) {
		for (let i = 0; i < owned; i += 1) {
			const s = w.syms[i];
			if (isLocalProc(s)) continue;
			snap.syms.push(s);
			snap.at.push(i as int32);
			snap.flagItems.push(s.symFlags.toItems());
			snap.state.push(s.state as int32);
			snap.flags.push(s.symFlags.toItems().join(","));
			snap.mutated.push(s.mutatedParams as int32);
			snap.sunk.push(s.sunkParams as int32);
			snap.slot.push(s.duVariantSlot as int32);
			snap.type.push(s.symbolType);
			snap.overloads.push(s.overloads.slice());
			snap.subclasses.push(s.subclasses == null ? null : s.subclasses.slice());
		}
		for (let i = 0; i < w.types.length - namedTypes; i += 1) {
			const t = w.types[i];
			if (wellKnown.has(t)) continue;
			snap.shapes.push(t);
			snap.shapeKind.push(t.kind as int32);
			snap.shapeFlags.push(t.typeFlags as uint32);
			snap.shapeChildren.push(t.typeChildren.slice());
			snap.shapeReturn.push(t.typeReturn);
			snap.shapeExtra.push(t.typeExtra);
			snap.shapeName.push(t.typeName);
			snap.shapeOps.push(t.attachedOps.slice());
		}
	}
	flowStop(stageT ? "enc.t.home" : "enc.a.home", fEnc);
	fEnc = flowStart();
	const text = o.lines.join("\n");
	flowStop(stageT ? "enc.t.join" : "enc.a.join", fEnc);
	return text;
}

function claimSymAt(o: UnitOut, s: Symbol): int32 {
	const at = o.w.idxSym(s);
	if (at < 0) o.fail(`a fact names symbol '${s.name}' of ${s.modulePath}, which is outside the unit`);
	return at;
}

function claimTypesAt(o: UnitOut, types: (Type | null)[]): int32[] {
	return types.map((t: Type | null): int32 => {
		if (t == null) return -1;
		const at = o.w.idxType(t);
		if (at < 0) o.fail(`a fact names a type '${t.typeName}' outside the unit`);
		return at;
	});
}

function claimNodeAt(o: UnitOut, n: Node | null): int32 {
	if (n == null) return -1;
	const at = o.w.idxNode(n);
	if (at < 0) o.fail(`a fact names a node of kind ${n.kind as int32} outside the unit`);
	return at;
}

function putPub(o: UnitOut, pub: LoweredPub): void {
	o.begin("o");
	o.putInt(pub.ops.length);
	o.end();
	for (const op of pub.ops) {
		o.begin("O");
		o.putText(op.key);
		o.putSym(op.sym);
		o.putBool(op.canon);
		o.putBool(op.seeded == true);
		o.end();
	}
	o.begin("g");
	o.putInt(pub.diagnostics.length);
	o.end();
	for (const d of pub.diagnostics) {
		o.begin("E");
		o.putText(d.message);
		o.putInt(d.line);
		o.putInt(d.column);
		o.putInt(d.severity as int32);
		o.end();
	}
	o.begin("a");
	o.putIntList(pub.asyncHits);
	o.end();
	o.begin("x");
	o.putTexts(pub.ctxTexts);
	o.end();
	o.begin("z");
	o.putTexts(pub.seededNames);
	o.end();
	let offered = 0;
	for (const keys of pub.offers.keys) offered += keys.length;
	o.begin("h");
	o.putInt(offered);
	o.end();
	for (let kind = 0; kind < 3; kind += 1) {
		for (let i = 0; i < pub.offers.keys[kind].length; i += 1) {
			o.begin("H");
			o.putInt(kind);
			o.putText(pub.offers.keys[kind][i]);
			o.putNode(pub.offers.bodies[kind][i]);
			o.putText(lowerNodeDigest(pub.offers.bodies[kind][i]));
			o.end();
		}
	}
}

function movedSymbol(written: Symbol, live: Symbol): boolean {
	return written.state != live.state || written.symFlags != live.symFlags || written.mutatedParams != live.mutatedParams || written.sunkParams != live.sunkParams || written.duVariantSlot != live.duVariantSlot;
}

function sameSymbol(a: Symbol, b: Symbol): string {
	if (a.name != b.name) return "name";
	if (a.symbolKind != b.symbolKind) return "symbolKind";
	if (a.modulePath != b.modulePath) return "modulePath";
	if (a.nativeName != b.nativeName) return "nativeName";
	if (a.exportName != b.exportName) return "exportName";
	if (a.codegenDecl != b.codegenDecl) return "codegenDecl";
	if (a.errorReason != b.errorReason) return "errorReason";
	if (a.headerPath != b.headerPath) return "headerPath";
	if (a.jsModulePath != b.jsModulePath) return "jsModulePath";
	if (a.overloadIdx != b.overloadIdx) return "overloadIdx";
	if (a.disamb != b.disamb) return "disamb";
	if (a.itemModule != b.itemModule) return "itemModule";
	if (a.item != b.item) return "item";
	if (a.builtinKind != b.builtinKind) return "builtinKind";
	return "";
}

// What a unit that names another module's claimed symbol or type reads about it: the answer is the same when the owner is lowered again if nothing that tells the symbol apart moved, wherever it sits in the owner's table.
export function claimedSymbolIdentity(s: Symbol): string {
	return `${s.name}|${s.symbolKind as number}|${portableModulePath(buildModuleNameRoots(), s.modulePath)}|${s.disamb}|${s.overloadIdx}|${s.nativeName}|${s.exportName}|${s.builtinKind as number}|${s.symbolType == null ? "-" : claimedTypeIdentity(s.symbolType)}`;
}

function sortedKeys(m: HashMap<string, string>): string[] {
	const out: string[] = [];
	for (const k of m.keys()) out.push(k);
	out.sort();
	return out;
}

// What a reader depends on of a symbol another module owns, as a digest, kept for the build because every reader of a symbol asks.
export function itemSymbolIdentity(reg: LoweredHomes, s: Symbol): string {
	const held = reg.symIdentity.get(s);
	if (held != null) return held;
	const id = hashContent(claimedSymbolIdentity(s));
	reg.symIdentity.set(s, id);
	return id;
}

// The identity an item a reader stored has in this build now, "" when no module of it holds the name: a claim name stands for a symbol or a type, a key for a symbol.
export function itemIdentityNow(reg: LoweredHomes, kind: string, name: string): string {
	if (kind == "c") {
		const at = name.lastIndexOf("#");
		if (at < 0) throw new Error(`internal: the claim name ${name} has no position`);
		if (name.charAt(at + 1) == "t" && name.charAt(at + 2) >= "0" && name.charAt(at + 2) <= "9") {
			const t = reg.homes.typesByName.get(name);
			return t == null ? "" : claimedTypeIdentity(t);
		}
	} else if (kind != "k") throw new Error(`internal: the item kind '${kind}' of ${name} is neither a claim nor a key`);
	const s = reg.homes.symsByName.get(name);
	return s == null ? "" : itemSymbolIdentity(reg, s);
}

const PLAIN_WRAPPER_NAME = "~";

// A claimed type is told apart by everything a unit restores of it, flags included, as the reference interns a type by its content: `typeKey` does not tell a read-only view from the type it views, and an owner holds many unions of one key.
export function claimedTypeIdentity(t: Type): string {
	const memo = _unitIdentities;
	if (memo == null) return hashContent(typeContent(t, []));
	const held = memo.get(t);
	if (held != null) return held;
	const id = hashContent(typeContent(t, []));
	memo.set(t, id);
	return id;
}

let _unitContents: HashMap<Type, string> | null = null;
let _unitIdentities: HashMap<Type, string> | null = null;
let _backRefs: int32 = 0;

function withUnitTypeMemo<T>(body: () => T): T {
	if (_unitContents != null) throw new Error("internal: a unit's type identities are memoised while another unit is being written");
	_unitContents = new HashMap<Type, string>();
	_unitIdentities = new HashMap<Type, string>();
	try {
		return body();
	} finally {
		_unitContents = null;
		_unitIdentities = null;
	}
}

function typeContent(t: Type | null, open: Type[]): string {
	if (t == null) return "-";
	for (let i = 0; i < open.length; i += 1) if (open[i] == t) {
		_backRefs += 1;
		return `^${open.length - i}`;
	}
	const memo = _unitContents;
	if (memo != null) {
		const held = memo.get(t);
		if (held != null) return held;
	}
	const sym = t.sym;
	if (sym != null) {
		const own = sym.symbolType;
		if (own == t) return `=${lowerSymKey(sym)}#0`;
		if (own != null && own.kind == TypeKind.Ref && own.typeReturn == t && isNominalKind(t.kind)) return `=${lowerSymKey(sym)}#1`;
	}
	const refsBefore = _backRefs;
	open.push(t);
	const parts: string[] = [`${t.kind as number}|${t.typeFlags as uint32}|${t.typeValue}|${t.callConv as number}|${t.typeName}|${t.typeNames.join(",")}`];
	parts.push(`c${t.typeChildren.length}`);
	for (const c of t.typeChildren) parts.push(typeContent(c, open));
	parts.push(typeContent(t.typeReturn, open));
	parts.push(typeContent(t.typeExtra, open));
	parts.push(lowerSymKey(t.sym));
	parts.push(t.optionalFields == null ? "-" : t.optionalFields.join(","));
	if (t.heldFields == null) parts.push("-");
	else {
		parts.push(`h${t.heldFields.length}`);
		for (const h of t.heldFields) parts.push(typeContent(h, open));
	}
	parts.push(`o${t.attachedOps.length}`);
	for (const op of t.attachedOps) parts.push(lowerSymKey(op));
	parts.push(mutableMemo(t, open) ? "-" : typeContent(t.mutableView, open));
	parts.push(typeContent(t.typeInst, open));
	parts.push(typeContent(t.typeParamDefault, open));
	parts.push(typeContent(t.ownedType, open));
	parts.push(typeContent(t.plainType, open));
	parts.push(lowerSymKey(t.defaultsFrom));
	open.pop();
	const text = `(${parts.join(";")})`;
	if (memo != null && _backRefs == refsBefore) memo.set(t, text);
	return text;
}

// The mutable form a read-only view makes of itself on first ask holds nothing the view does not, so whether a module has asked for it yet is no part of the view.
function mutableMemo(t: Type, open: Type[]): boolean {
	const m = t.mutableView;
	if (m == null || !isReadonlyView(t)) return false;
	if (m.kind != t.kind || m.typeName != t.typeName || m.typeNames.join(",") != t.typeNames.join(",") || (m.typeFlags as uint32) != (t.typeFlags.excl(TypeFlag.IsReadonly) as uint32) || m.callConv != t.callConv) return false;
	if (lowerSymKey(m.sym) != lowerSymKey(t.sym) || m.typeChildren.length != t.typeChildren.length) return false;
	const same = (a: Type | null, b: Type | null): boolean => a == b || typeContent(a, open) == typeContent(b, open);
	for (let i = 0; i < m.typeChildren.length; i += 1) if (!same(m.typeChildren[i], t.typeChildren[i])) return false;
	return same(m.typeReturn, t.typeReturn) && same(m.typeExtra, t.typeExtra) && same(m.typeInst, t.typeInst);
}

// The identity of what a claim name stands for in this build now, "" when no module of it holds the name.
export function claimedIdentityNow(reg: LoweredHomes, name: string): string {
	const at = name.lastIndexOf("#");
	if (at < 0) throw new Error(`internal: the claim name ${name} has no position`);
	if (name.charAt(at + 1) == "t" && name.charAt(at + 2) >= "0" && name.charAt(at + 2) <= "9") {
		const t = reg.homes.typesByName.get(name);
		return t == null ? "" : claimedTypeIdentity(t);
	}
	const s = reg.homes.symsByName.get(name);
	return s == null ? "" : claimedSymbolIdentity(s);
}

// A claimed symbol is named by its own name, and a claimed type by its structural key and its content, with the number of those before it in its module that share it, as the reference names a local `ident.disamb`, so a symbol another module adds or drops elsewhere does not rename it.
// A name this unit took from the stage-T claims counts for the base it names, so a name made later for the same base does not repeat it.
function seedClaimCounter(seen: HashMap<string, int32>, name: string, head: string): void {
	if (!name.startsWith(head)) return;
	const dot = name.indexOf(".", head.length);
	if (dot < 0) return;
	const digits = name.substring(head.length, dot);
	if (digits == "") return;
	for (let i = 0; i < digits.length; i += 1) if (digits.charCodeAt(i) < 48 || digits.charCodeAt(i) > 57) return;
	const base = name.substring(dot + 1);
	const n = (parseInt(digits) as int32) + 1;
	if ((seen.get(base) ?? 0) < n) seen.set(base, n);
}

function claimNameOf(modPath: string, name: string, seen: HashMap<string, int32>, mark: string, taken: HashMap<string, unknown> | null = null): string {
	const base = name.replaceAll("#", "\u0002");
	let n = seen.get(base) ?? 0;
	let claim = `@${unitModuleKey(modPath)}#${mark}${n}.${base}`;
	while (taken != null && taken.has(claim)) {
		n += 1;
		claim = `@${unitModuleKey(modPath)}#${mark}${n}.${base}`;
	}
	seen.set(base, n + 1);
	return claim;
}

function sameIdentity(a: Symbol, b: Symbol): string {
	if (a.name != b.name) return "name";
	if (a.symbolKind != b.symbolKind) return "symbolKind";
	if (a.modulePath != b.modulePath) return "modulePath";
	if (a.disamb != b.disamb) return "disamb";
	return "";
}

function keyedText(s: Symbol): string {
	return `${s.symbolKind} '${s.name}' minted as item ${s.item} of module ${s.itemModule}`;
}

function holdersOf(reg: LoweredHomes, key: string, syms: readonly Symbol[]): string {
	const found: string[] = [];
	const held = reg.homes.symsByName.get(key);
	if (held != null) found.push(keyedText(held));
	for (const s of syms) if (s != held && hasSymbolKey(s) && symbolKey(s) == key) found.push(keyedText(s));
	return found.length == 0 ? "" : ` (${found.join(" and ")})`;
}

function sameTypeIdentity(a: Type, b: Type): string {
	if (a.kind != b.kind) return "kind";
	if (a.typeName != b.typeName) return "typeName";
	return "";
}

function sameType(a: Type, b: Type): string {
	if (a.kind != b.kind) return "kind";
	if (a.typeName != b.typeName) return "typeName";
	if (a.typeValue != b.typeValue) return "typeValue";
	if (a.callConv != b.callConv) return "callConv";
	return "";
}

function unresolvedOf(u: UnitIn, reg: LoweredHomes): string[] {
	const missing: string[] = [];
	for (const name of u.objs.typeNames) if (!reg.homes.typesByName.has(name)) missing.push(name);
	for (const name of u.objs.symNames) if (!reg.homes.symsByName.has(name)) missing.push(name);
	return missing;
}

function missingNames(modPath: string, u: UnitIn, reg: LoweredHomes, refusal: ((name: string) => string) | null = null): void {
	const missing = unresolvedOf(u, reg);
	if (missing.length == 0) return;
	if (refusal != null) throw new Error(refusal(missing[0]));
	const more = missing.length > 1 ? ` (and ${missing.length - 1} more, first of them ${missing.length > 2 ? missing[1] : ""})` : "";
	throw new Error(`internal: lowered tree of ${modPath} names ${missing[0]}, which no module of this build defines${more}`);
}

// A unit names the modules its symbols were minted by in its own order, in the row after its tree and publication.
function itemPathsAfterRoot(u: UnitIn): string[] {
	let tag = u.rd.startRow();
	while (tag >= 0 && tag != 113) {
		u.rd.skipRow();
		tag = u.rd.startRow();
	}
	if (tag < 0) return [];
	u.peeked = tag;
	u.row("q");
	const paths = u.getTexts().map(loadedPath);
	u.close();
	return paths;
}

function adoptItemModules(syms: Symbol[], itemPaths: string[]): void {
	for (const s of syms) if (s.itemModule >= 0 && s.itemModule < itemPaths.length) s.itemModule = moduleItemId(itemPaths[s.itemModule]);
}

export function decodeLowered(text: string, modPath: string, ctx: CheckerContext, reg: LoweredHomes, refusal: ((name: string) => string) | null = null): Node {
	const u = new UnitIn(text);
	const key = `\nK\t${escapeP(unitModuleKey(modPath))}`;
	const full = text.startsWith(LOWERED_FULL_MAGIC);
	const header = `${full ? LOWERED_FULL_MAGIC : LOWERED_MAGIC}${key}`;
	if (!text.startsWith(header)) throw new Error(`internal: the lowered tree text is not the one of ${modPath}`);
	u.rd.pos = header.byteLength as int32;
	u.objs.homes = reg.homes;
	u.objs.lowered = true;
	let tag = u.rd.startRow();
	while (tag >= 0 && u.objs.readObjectRow(tag, u.rd)) {
		if (u.rd.bad) throw new Error(`internal: lowered tree of ${modPath} has a malformed object row`);
		tag = u.rd.startRow();
	}
	u.peeked = tag;
	const syms = u.objs.syms;
	const types = u.objs.types;
	let nameTexts: string[] = [];
	if (u.row("i")) {
		nameTexts = u.getTexts();
		u.close();
	}
	const names = new DefinedNames();
	if (u.problem == "" && u.row("d")) {
		const n = u.getCount();
		u.close();
		for (let i = 0; i < n && u.problem == ""; i += 1) {
			if (!u.row("D")) break;
			names.keys.push(u.getText());
			names.syms.push(u.getI32());
			names.ownTypes.push(u.getI32());
			names.nominalTypes.push(u.getI32());
			u.close();
		}
	}
	let claimedSyms: int32[] = [];
	let claimedTypes: int32[] = [];
	let claimedTypeNames: string[] = [];
	if (u.problem == "" && u.row("c")) {
		claimedSyms = u.getIntList();
		claimedTypes = u.getIntList();
		u.getIntList();
		claimedTypeNames = u.getTexts();
		u.close();
	}
	let claimedSymNames: string[] = [];
	if (full && u.problem == "" && u.row("r")) {
		claimedSymNames = u.getTexts();
		u.close();
	}
	let root: Node | null = null;
	if (u.problem == "" && u.row("p")) {
		root = u.getNode();
		u.close();
	}
	if (u.problem != "" || root == null) throw new Error(`internal: lowered tree of ${modPath} cannot be read: ${u.problem != "" ? u.problem : "no root"}`);
	adoptItemModules(syms, itemPathsAfterRoot(u));
	if (nameTexts.length > syms.length) throw new Error(`internal: lowered tree of ${modPath} names ${nameTexts.length} symbols of ${syms.length}`);
	missingNames(modPath, u, reg, refusal);
	const adopted = new HashSet<int32>();
	for (let i = 0; i < names.keys.length; i += 1) {
		const key = names.keys[i];
		const si = names.syms[i];
		const live = reg.homes.symsByName.get(key);
		if (live == null || si < 0 || si >= syms.length) throw new Error(`internal: lowered tree of ${modPath} defines ${key}, which no module of this build holds`);
		const moved = sameSymbol(syms[si], live);
		if (moved != "") throw new Error(`internal: lowered tree of ${modPath} reads ${key} back with another ${moved}`);
		if (movedSymbol(syms[si], live)) reg.movedSyms += 1;
		syms[si] = live;
		adopted.add(si);
		u.objs.keptSym.add(si);
		const tis: int32[] = [names.ownTypes[i], names.nominalTypes[i]];
		for (let k = 0; k < 2; k += 1) {
			const ti = tis[k];
			if (ti < 0) continue;
			const held = reg.homes.typesByName.get(`${key}#${k}`);
			if (held == null || ti >= types.length) throw new Error(`internal: lowered tree of ${modPath} defines ${key}#${k}, which no module of this build holds`);
			const typeMoved = sameType(types[ti], held);
			if (typeMoved != "") throw new Error(`internal: lowered tree of ${modPath} reads ${key}#${k} back with another ${typeMoved}`);
			types[ti] = held;
			u.objs.typeWellKnown[ti] = 0;
		}
	}
	const seenSymNames = new HashMap<string, int32>();
	for (let k = 0; k < claimedSyms.length; k += 1) {
		const i = claimedSyms[k];
		const name = i >= 0 && i < syms.length ? (k < claimedSymNames.length ? claimedSymNames[k] : claimNameOf(modPath, syms[i].name, seenSymNames, "")) : "";
		const live = reg.homes.symsByName.get(name);
		if (live == null || i < 0 || i >= syms.length) throw new Error(`internal: lowered tree of ${modPath} claims ${name}, which no module of this build holds`);
		const moved = sameSymbol(syms[i], live);
		if (moved != "") throw new Error(`internal: lowered tree of ${modPath} reads ${name} (${live.name}) back with another ${moved}`);
		if (movedSymbol(syms[i], live)) reg.movedSyms += 1;
		syms[i] = live;
		adopted.add(i);
		u.objs.keptSym.add(i);
	}
	for (let k = 0; k < claimedTypes.length; k += 1) {
		const i = claimedTypes[k];
		const name = claimedTypeNames[k];
		const live = reg.homes.typesByName.get(name);
		if (live == null || i < 0 || i >= types.length) throw new Error(`internal: lowered tree of ${modPath} claims ${name}, which no module of this build holds`);
		const moved = sameType(types[i], live);
		if (moved != "") throw new Error(`internal: lowered tree of ${modPath} reads ${name} (${live.typeName}) back with another ${moved}`);
		types[i] = live;
		u.objs.typeWellKnown[i] = 0;
	}
	if (!u.objs.linkTypesAndSymbols()) throw new Error(`internal: lowered tree of ${modPath}: a type or symbol row does not link${u.objs.missing != "" ? ` (${u.objs.missing})` : ""}`);
	if (!u.objs.linkNodes(u.rd)) throw new Error(`internal: lowered tree of ${modPath}: a node row does not link (first bad: node ${u.objs.badNode} of kind ${u.objs.badNode >= 0 ? u.objs.nodes[u.objs.badNode].kind.toString() : "?"})`);
	reg.nodeRows.push(u.objs.nodes);
	const cache = ctx.table.identCache;
	for (let i = 0; i < nameTexts.length; i += 1) {
		const held = syms[i].nameId > 0 ? identName(cache, syms[i].nameId) : "";
		if (held != nameTexts[i]) throw new Error(`internal: lowered tree of ${modPath} reads symbol '${syms[i].name}' back with the name id of '${nameTexts[i]}', not '${held}'`);
	}
	return root;
}

export class LoweredStaged {
	modPath: string = "";
	ctx: CheckerContext = null as unknown as CheckerContext;
	text: string = "";
}

export function stageLowered(modPath: string, tree: Node, ctx: CheckerContext, reg: LoweredHomes): void {
	const t0 = flowStart();
	const m0 = performance.now();
	const text = encodeLowered(modPath, tree, ctx, reg);
	reg.encodeMs += performance.now() - m0;
	flowStop("lowered.encode", t0);
	flowTally("lowered.bytes", text.length);
	reg.bytes += text.length;
	reg.modules += 1;
	const held = new LoweredStaged();
	held.modPath = modPath;
	held.ctx = ctx;
	held.text = text;
	reg.staged.push(held);
}

export function readStagedLowered(reg: LoweredHomes, into: HashMap<string, Node>): void {
	const decoded: Node[] = [];
	for (const held of reg.staged) {
		const t1 = flowStart();
		const m1 = performance.now();
		decoded.push(decodeLowered(held.text, held.modPath, held.ctx, reg));
		reg.decodeMs += performance.now() - m1;
		flowStop("lowered.decode", t1);
	}
	for (let i = 0; i < decoded.length; i += 1) {
		const path = reg.staged[i].modPath;
		const old = into.get(path);
		if (old != null) reg.kept.push(old);
		into.set(path, decoded[i]);
	}
	reg.staged = [];
}

export function loweredRoundTripLine(reg: LoweredHomes): string {
	return `lowered round trip: ${reg.modules} modules, encode ${Math.round(reg.encodeMs)}ms, decode ${Math.round(reg.decodeMs)}ms, ${reg.bytes} bytes, ${reg.nodes} nodes, ${reg.syms} symbols, ${reg.types} types, ${reg.movedSyms} symbols whose state moved after their unit was written`;
}

export function loweredUnitsDir(): string {
	return env.get("MSC_LOWER_UNITS");
}

export function loweredUnitsMode(): string {
	const mode = env.get("MSC_LOWER_UNITS_MODE");
	if (loweredUnitsDir() == "") return "";
	if (mode != "write" && mode != "load" && mode != "rw") throw new Error(`internal: MSC_LOWER_UNITS_MODE is '${mode}', expected write, load or rw`);
	return mode;
}

function storedPath(modPath: string): string {
	return modPath == "" ? "" : portableModulePath(buildModuleNameRoots(), modPath);
}

const loadedPaths = new HashMap<string, string>();
let loadedPathsRoots: string[] = ["", "", ""];

// A stored module path under this build's roots, resolved once per path text while the roots stay the same.
function loadedPath(text: string): string {
	const roots = buildModuleNameRoots();
	if (roots.compiler != loadedPathsRoots[0] || roots.packages != loadedPathsRoots[1] || roots.project != loadedPathsRoots[2]) {
		loadedPaths.clear();
		loadedPathsRoots = [roots.compiler, roots.packages, roots.project];
	}
	const held = loadedPaths.get(text);
	if (held != null) return held;
	const path = resolvePortableModulePath(roots, text);
	loadedPaths.set(text, path);
	return path;
}

export function unitModuleKey(modPath: string): string {
	if (modPath.startsWith("//S/") || modPath.startsWith("//P/")) return modPath;
	const roots = buildModuleNameRoots();
	const rooted = rootModulePath(modPath, roots);
	if (rooted.mark == "" && isAbsolute(rooted.path)) throw new Error(`internal: the module ${modPath} is under no module root, so a unit cannot name it apart from this checkout`);
	return rootedModuleKey(roots, modPath);
}

export function loweredSourceDigest(rawSource: string): string {
	return sha256Hex(rawSource.asBytes());
}

function unitFile(dir: string, modPath: string): string {
	return `${dir}/${hashContent(unitModuleKey(modPath))}.lu`;
}

export class LoweredToWrite {
	modPath: string = "";
	tree: Node = null as unknown as Node;
	ctx: CheckerContext = null as unknown as CheckerContext;
	rawSource: string = "";
	pub: LoweredPub = new LoweredPub();
}

export function writeLoweredUnits(dir: string, mods: LoweredToWrite[], config: string, compiler: string): string {
	const made = ensureDir(dir);
	if (!made.ok) throw new Error(`internal: the lowered unit directory ${dir} cannot be made`);
	const reg = new LoweredHomes();
	let bytes = 0;
	const t0 = performance.now();
	for (const m of mods) {
		const guard = new LoweredGuard();
		guard.source = loweredSourceDigest(m.rawSource);
		guard.config = config;
		guard.compiler = compiler;
		const text = encodeLowered(m.modPath, m.tree, m.ctx, reg, m.pub, guard);
		if (!publishRows(unitFile(dir, m.modPath), text)) throw new Error(`internal: the lowered unit of ${m.modPath} cannot be written`);
		bytes += text.length;
	}
	return `lowered units written: ${mods.length} modules, ${bytes} bytes, ${Math.round(performance.now() - t0)}ms`;
}

export class LoweredToLoad {
	modPath: string = "";
	program: Node = null as unknown as Node;
	ctx: CheckerContext = null as unknown as CheckerContext;
	rawSource: string = "";
}

export class LoadedLowered {
	modPath: string = "";
	tree: Node = null as unknown as Node;
	pub: LoweredPub = new LoweredPub();
}

class StoredPath {
	param: int32 = 0;
	thisFirst: boolean = false;
	steps: string[] = [];
	indexes: int32[] = [];
	types: int32[] = [];
}

class StoredClaim {
	sym: int32 = 0;
	construction: boolean = false;
	digest: string = "";
	flags: int32 = 0;
	refParamWrites: int32 = 0;
	refParamElementWrites: int32 = 0;
	slots: string[] = [];
	holders: int32[] = [];
	paramCalls: int32[] = [];
	edgeReads: int32[] = [];
	refTargets: int32[] = [];
	retained: int32 = 0;
	views: string[] = [];
	viewHolders: int32[] = [];
	storage: StoredPath[] = [];
}

export class OpenUnit {
	stageT: boolean = false;
	modPath: string = "";
	ctx: CheckerContext = null as unknown as CheckerContext;
	u: UnitIn = null as unknown as UnitIn;
	nameTexts: string[] = [];
	names: DefinedNames = new DefinedNames();
	claimedSyms: int32[] = [];
	claimedSymNames: string[] = [];
	claimedTypes: int32[] = [];
	claimedTypeNames: string[] = [];
	declPairs: int32[] = [];
	root: Node = null as unknown as Node;
	deferred: boolean = false;
	nodeDir: string = "";
	applied: boolean = false;
	rootAt: int32 = -1;
	offerAt: int32[] = [];
	offerKinds: int32[] = [];
	topRoutines: int32[] | null = null;
	topOwners: int32[] | null = null;
	decodedFor: string = "";
	adoptSym: int32[] = [];
	adoptSymShell: Symbol[] = [];
	adoptType: int32[] = [];
	adoptTypeShell: Type[] = [];
	keptTypes: HashSet<Type> = new HashSet<Type>();
	opKeys: string[] = [];
	opSyms: int32[] = [];
	opCanon: boolean[] = [];
	opSeeded: boolean[] = [];
	seededNames: string[] = [];
	diagnostics: ModuleError[] = [];
	asyncHits: int32[] = [];
	offers: PublishedOffers = new PublishedOffers();
	offerDigests: string[] = [];
	ctxTexts: string[] = [];
	headOps: int32 = 0;
	flagBinding: int32[] = [];
	flagSym: int32[] = [];
	tempCounter: int32 = 0;
	duAt: int32[] = [];
	duHead: int32 = 0;
	heldAt: int32[] = [];
	heldHead: int32 = 0;
	flagTexts: string[] = [];
	textsHead: int32 = 0;
	mints: string[] = [];
	mintsHead: int32 = 0;
	tails: int32[] = [];
	contractFn: int32[] = [];
	contractClone: int32[] = [];
	contractParams: int32[][] = [];
	contractSlots: string[][] = [];
	contractHolders: int32[][] = [];
	factRows: StoredClaim[] = [];
	factGlobals: int32[] = [];
	factGlobalFrees: int32[] = [];
	anCtxTexts: string[] = [];
	lateAt: int32[] = [];
	lateFlags: int32[][] = [];
	pendingFresh: HashSet<Symbol> | null = null;
	pendingRewritten: HashSet<Symbol> | null = null;
}

function headerMiss(text: string, modPath: string, expected: LoweredGuard, into: ProbedUnits): boolean {
	const want = [LOWERED_MAGIC, `K\t${escapeP(unitModuleKey(modPath))}`, `G\tsource\t${expected.source}`, `G\tconfig\t${escapeP(expected.config)}`, `G\tcompiler\t${escapeP(expected.compiler)}`];
	const which = ["format", "module path", "module source", "config", "compiler"];
	let at = 0;
	for (let k = 0; k < want.length; k += 1) {
		const stop = text.indexOf("\n", at);
		const line = stop < 0 ? text.substring(at) : text.substring(at, stop);
		if (line != want[k]) {
			into.reason = which[k];
			return true;
		}
		at = stop < 0 ? text.length : stop;
		if (k + 1 < want.length) at += 1;
	}
	into.texts.push(text);
	into.headerEnds.push(at as int32);
	return false;
}

function homeChecked(reg: LoweredHomes, modPath: string, program: Node): Symbol[] {
	const w = new RowWriter();
	w.ownPath = modPath;
	w.enqNode(program);
	w.closeOver();
	const own: Symbol[] = [];
	for (const s of w.syms) if (s.modulePath == modPath) own.push(s);
	const twice = reg.homes.homeSymbols(own);
	if (twice != "") throw new Error(`internal: the checked tree of ${modPath} defines ${twice} twice${holdersOf(reg, twice, own)}`);
	return own;
}

// The symbols a tree defines as it stands after preparation and settling, which minted routines of its own (the callback readers' clones), held under their keys so a stored unit that defines the same key reads back the Symbol this build made.
export function homeTreeSymbols(reg: LoweredHomes, modPath: string, tree: Node): void {
	homeChecked(reg, modPath, tree);
}

// The module's own symbols as its loaded stage-T unit holds them: the unit was written from the closure of the same tree, so a module that runs no preparation of its own is homed from them without a walk of its tree.
export function unitOwnSymbols(p: OpenUnit, modPath: string): Symbol[] {
	return p.u.objs.syms.filter((s: Symbol): boolean => s.modulePath == modPath);
}

export function homeOwnSymbols(reg: LoweredHomes, modPath: string, own: Symbol[]): void {
	const twice = reg.homes.homeSymbols(own);
	if (twice != "") throw new Error(`internal: the stage-T unit of ${modPath} defines ${twice} twice${holdersOf(reg, twice, own)}`);
}

export function ownSymbolsDiffer(modPath: string, tree: Node, own: Symbol[]): string {
	const w = new RowWriter();
	w.ownPath = modPath;
	w.enqNode(tree);
	w.closeOver();
	const walked: Symbol[] = [];
	for (const s of w.syms) if (s.modulePath == modPath) walked.push(s);
	const a = new HomeTable();
	const b = new HomeTable();
	const twiceA = a.homeSymbols(walked);
	const twiceB = b.homeSymbols(own);
	if (twiceA != "" || twiceB != "") return `${twiceA != "" ? `the walk defines ${twiceA} twice` : `the unit defines ${twiceB} twice`}`;
	for (const key of a.symsByName.keys()) if (b.symsByName.get(key) != a.symsByName.get(key)) return `symbol ${key}: ${b.symsByName.has(key) ? "the unit holds another symbol" : "the walk reaches it, the unit does not"}`;
	for (const key of b.symsByName.keys()) if (!a.symsByName.has(key)) return `symbol ${key}: the unit holds it, the walk does not reach it`;
	for (const key of a.typesByName.keys()) if (b.typesByName.get(key) != a.typesByName.get(key)) return `type ${key}: ${b.typesByName.has(key) ? "the unit holds another type" : "the walk reaches it, the unit does not"}`;
	for (const key of b.typesByName.keys()) if (!a.typesByName.has(key)) return `type ${key}: the unit holds it, the walk does not reach it`;
	return "";
}

export class ProbedUnits {
	reason: string = "";
	culprit: string = "";
	texts: string[] = [];
	headerEnds: int32[] = [];
}

export function probeLoweredUnits(dir: string, mods: LoweredToLoad[], config: string, compiler: string): ProbedUnits {
	const out = new ProbedUnits();
	for (const m of mods) {
		out.culprit = m.modPath;
		const path = unitFile(dir, m.modPath);
		if (!exists(path)) {
			out.reason = "no unit";
			return out;
		}
		const file = readFile(path);
		if (!file.ok) {
			out.reason = "unreadable";
			return out;
		}
		const sealed = checkedRowPayload(file.value);
		if (sealed == null) {
			out.reason = "payload checksum";
			return out;
		}
		const expected = new LoweredGuard();
		expected.source = loweredSourceDigest(m.rawSource);
		expected.config = config;
		expected.compiler = compiler;
		if (headerMiss(sealed, m.modPath, expected, out)) return out;
	}
	out.culprit = "";
	return out;
}

function parseUnit(text: string, headerEnd: int32, modPath: string, ctx: CheckerContext, reg: LoweredHomes, stageT: boolean, full: boolean = false, defer: boolean = false, nodeDir: string = ""): OpenUnit {
	const p = new OpenUnit();
	p.stageT = stageT;
	p.nodeDir = nodeDir;
	p.modPath = modPath;
	p.ctx = ctx;
	const log = reg.homedLog;
	const flowOf = stageT ? "t.open" : "a.open";
	const fPack = flowStart();
	const u = new UnitIn(text);
	flowStop(`${flowOf}.pack`, fPack);
	let itemPaths: string[] = [];
	p.u = u;
	u.rd.pos = headerEnd;
	u.objs.homes = reg.homes;
	u.objs.lowered = true;
	u.objs.deferNodes = defer;
	p.deferred = defer;
	let group = "";
	let fGroup = flowStart();
	let tag = u.rd.startRow();
	while (tag >= 0) {
		const now = tag == 78 ? "nodes" : tag == 83 || tag == 81 ? "syms" : tag == 84 || tag == 76 ? "types" : "other";
		if (now != group) {
			if (group != "") flowStop(`${flowOf}.rows.${group}`, fGroup);
			group = now;
			fGroup = flowStart();
		}
		if (!u.objs.readObjectRow(tag, u.rd)) break;
		if (u.rd.bad) throw new Error(`internal: lowered unit of ${modPath} has a malformed object row`);
		tag = u.rd.startRow();
	}
	if (group != "") flowStop(`${flowOf}.rows.${group}`, fGroup);
	const fRest = flowStart();
	u.peeked = tag;
	if (u.row("i")) {
		p.nameTexts = u.getTexts();
		u.close();
	}
	if (u.problem == "" && u.row("d")) {
		const n = u.getCount();
		u.close();
		for (let i = 0; i < n && u.problem == ""; i += 1) {
			if (!u.row("D")) break;
			p.names.keys.push(u.getText());
			p.names.syms.push(u.getI32());
			p.names.ownTypes.push(u.getI32());
			p.names.nominalTypes.push(u.getI32());
			u.close();
		}
	}
	if (u.problem == "" && u.row("c")) {
		p.claimedSyms = u.getIntList();
		p.claimedTypes = u.getIntList();
		p.declPairs = u.getIntList();
		p.claimedTypeNames = u.getTexts();
		u.close();
	}
	if (full && u.problem == "" && u.row("r")) {
		p.claimedSymNames = u.getTexts();
		u.close();
	}
	if (u.problem == "" && u.row("p")) {
		if (defer) p.rootAt = u.getI32();
		else {
			const root = u.getNode();
			if (root != null) p.root = root;
		}
		u.close();
	}
	if (stageT && u.problem == "" && u.row("j")) {
		p.topRoutines = u.getIntList();
		p.topOwners = u.getIntList();
		u.close();
	}
	if (u.problem == "" && u.row("o")) {
		const n = u.getCount();
		u.close();
		for (let i = 0; i < n && u.problem == ""; i += 1) {
			if (!u.row("O")) break;
			p.opKeys.push(u.getText());
			p.opSyms.push(u.getI32());
			p.opCanon.push(u.getBool());
			p.opSeeded.push(u.getBool());
			u.close();
		}
	}
	if (u.problem == "" && u.row("g")) {
		const n = u.getCount();
		u.close();
		for (let i = 0; i < n && u.problem == ""; i += 1) {
			if (!u.row("E")) break;
			const message = u.getText();
			const line = u.getI32();
			const column = u.getI32();
			const severity = u.getI32();
			u.close();
			p.diagnostics.push({ message, line, column, severity: severity as ErrorSeverity });
		}
	}
	if (u.problem == "" && u.row("a")) {
		p.asyncHits = u.getIntList();
		u.close();
	}
	if (u.problem == "" && u.row("x")) {
		p.ctxTexts = u.getTexts();
		u.close();
	}
	if (u.problem == "" && u.row("z")) {
		p.seededNames = u.getTexts();
		u.close();
	}
	if (u.problem == "" && u.row("h")) {
		const n = u.getCount();
		u.close();
		for (let i = 0; i < n && u.problem == ""; i += 1) {
			if (!u.row("H")) break;
			const kind = u.getI32();
			const key = u.getText();
			const at = defer ? u.getI32() : -1;
			const body = defer ? null : u.getNode();
			const digest = u.getText();
			u.close();
			if (kind < 0 || kind > 2 || (body == null && at < 0)) throw new Error(`internal: lowered unit of ${modPath} offers '${key}' as kind ${kind}`);
			p.offers.keys[kind].push(key);
			p.offers.digests[kind].push(digest);
			if (body != null) p.offers.bodies[kind].push(body);
			else {
				p.offerAt.push(at);
				p.offerKinds.push(kind);
			}
			p.offerDigests.push(digest);
		}
	}
	if (stageT || full) {
		if (u.problem == "" && u.row("u")) {
			p.headOps = u.getCount();
			u.close();
		}
		if (u.problem == "" && u.row("m")) {
			const n = u.getCount();
			u.close();
			for (let i = 0; i < n && u.problem == ""; i += 1) {
				if (!u.row("M")) break;
				p.flagBinding.push(u.getI32());
				p.flagSym.push(u.getI32());
				u.close();
			}
		}
		if (u.problem == "" && u.row("t")) {
			p.tempCounter = u.getI32();
			u.close();
		}
		if (u.problem == "" && u.row("v")) {
			p.duAt = u.getIntList();
			p.duHead = u.getCount();
			u.close();
		}
		if (u.problem == "" && u.row("n")) {
			p.heldAt = u.getIntList();
			p.heldHead = u.getCount();
			u.close();
		}
		if (u.problem == "" && u.row("f")) {
			p.flagTexts = u.getTexts();
			p.textsHead = u.getCount();
			u.close();
		}
		if (u.problem == "" && u.row("k")) {
			p.mints = u.getTexts().map((row: string): string => mapMintRowPaths(row, loadedPath));
			p.mintsHead = u.getCount();
			u.close();
		}
	}
	if (full) {
		if (u.problem == "" && u.row("b")) {
			p.tails = u.getIntList();
			u.close();
		}
		if (u.problem == "" && u.row("e")) {
			const n = u.getCount();
			u.close();
			for (let i = 0; i < n && u.problem == ""; i += 1) {
				if (!u.row("C")) break;
				p.contractFn.push(u.getI32());
				p.contractClone.push(u.getI32());
				p.contractParams.push(u.getIntList());
				p.contractSlots.push(u.getTexts());
				const holders: int32[] = [];
				const held = u.getCount();
				for (let h = 0; h < held; h += 1) holders.push(u.getI32());
				p.contractHolders.push(holders);
				u.close();
			}
		}
		if (u.problem == "" && u.row("x")) {
			const n = u.getCount();
			p.factGlobals = u.getIntList();
			p.factGlobalFrees = u.getIntList();
			u.close();
			for (let i = 0; i < n && u.problem == ""; i += 1) {
				if (!u.row("X")) break;
				const c = new StoredClaim();
				c.sym = u.getI32();
				c.construction = u.getBool();
				c.digest = u.getText();
				c.flags = u.getI32();
				c.refParamWrites = u.getI32();
				c.refParamElementWrites = u.getI32();
				c.slots = u.getTexts();
				c.holders = u.getIntList();
				c.paramCalls = u.getIntList();
				c.edgeReads = u.getIntList();
				c.refTargets = u.getIntList();
				c.retained = u.getI32();
				c.views = u.getTexts();
				c.viewHolders = u.getIntList();
				const paths = u.getCount();
				u.close();
				for (let k = 0; k < paths && u.problem == ""; k += 1) {
					if (!u.row("Z")) break;
					const path = new StoredPath();
					path.param = u.getI32();
					path.thisFirst = u.getBool();
					path.steps = u.getTexts();
					path.indexes = u.getIntList();
					path.types = u.getIntList();
					u.close();
					c.storage.push(path);
				}
				p.factRows.push(c);
			}
		}
		if (u.problem == "" && u.row("y")) {
			p.anCtxTexts = u.getTexts();
			u.close();
		}
	}
	if (u.problem == "" && u.row("q")) {
		itemPaths = u.getTexts().map(loadedPath);
		u.close();
	}
	if (u.problem != "" || (p.root == null && p.rootAt < 0)) throw new Error(`internal: lowered unit of ${modPath} cannot be read: ${u.problem != "" ? u.problem : "no root"}`);
	flowStop(`${flowOf}.rows.rest`, fRest);
	const fNames = flowStart();
	const syms = u.objs.syms;
	const types = u.objs.types;
	adoptItemModules(syms, itemPaths);
	if (p.nameTexts.length > syms.length) throw new Error(`internal: lowered unit of ${modPath} names ${p.nameTexts.length} symbols of ${syms.length}`);
	for (let i = 0; i < p.names.keys.length; i += 1) {
		const key = p.names.keys[i];
		const si = p.names.syms[i];
		if (si < 0 || si >= syms.length) throw new Error(`internal: lowered unit of ${modPath} defines ${key} at a symbol outside it`);
		const shell = syms[si];
		if (reg.homes.symsByName.has(key)) {
			const live = reg.homes.symsByName.get(key)!;
			const moved = sameIdentity(shell, live);
			if (moved != "") throw new Error(`internal: lowered unit of ${modPath} reads ${key} back with another ${moved}`);
			p.adoptSym.push(si);
			p.adoptSymShell.push(shell);
			syms[si] = live;
			if (full) u.objs.shellOfSym.set(live, shell);
		} else {
			if (!reg.homes.homeSym(key, shell)) throw new Error(`internal: lowered unit of ${modPath} defines ${key} twice${holdersOf(reg, key, [shell])}`);
			if (log != null) log.push(`s\t${key}`);
		}
		const tis: int32[] = [p.names.ownTypes[i], p.names.nominalTypes[i]];
		for (let k = 0; k < 2; k += 1) {
			const ti = tis[k];
			if (ti < 0) continue;
			if (ti >= types.length) throw new Error(`internal: lowered unit of ${modPath} defines ${key}#${k} at a type outside it`);
			const name = `${key}#${k}`;
			const shellType = types[ti];
			if (reg.homes.typesByName.has(name)) {
				const live = reg.homes.typesByName.get(name)!;
				const moved = sameTypeIdentity(shellType, live);
				if (moved != "") throw new Error(`internal: lowered unit of ${modPath} reads ${name} back with another ${moved}`);
				if (live != shellType) {
					p.adoptType.push(ti);
					p.adoptTypeShell.push(shellType);
					if (u.objs.typeWellKnown[ti] < 0) {
						types[ti] = live;
						if (full) u.objs.shellOfType.set(live, shellType);
					}
				}
			} else {
				if (!reg.homes.homeType(name, shellType)) throw new Error(`internal: lowered unit of ${modPath} defines ${name} twice`);
				if (log != null) log.push(`t\t${name}`);
			}
		}
	}
	flowStop(`${flowOf}.names.keys`, fNames);
	const fClaimSyms = flowStart();
	const seenSymNames = new HashMap<string, int32>();
	let checkedHooks: HashMap<string, Symbol> | null = null;
	for (let k = 0; k < p.claimedSyms.length; k += 1) {
		const i = p.claimedSyms[k];
		if (i < 0 || i >= syms.length) throw new Error(`internal: lowered unit of ${modPath} claims a symbol outside it`);
		const name = full ? p.claimedSymNames[k] : claimNameOf(modPath, syms[i].name, seenSymNames, "");
		if (name == null || name == "") throw new Error(`internal: lowered unit of ${modPath} claims a symbol with no name`);
		if (full && reg.homes.symsByName.has(name)) {
			const live = reg.homes.symsByName.get(name)!;
			const moved = sameIdentity(syms[i], live);
			if (moved != "") throw new Error(`internal: lowered unit of ${modPath} reads the claim ${name} back with another ${moved}`);
			p.adoptSym.push(i);
			p.adoptSymShell.push(syms[i]);
			if (full) u.objs.shellOfSym.set(live, syms[i]);
			syms[i] = live;
			continue;
		}
		if (checkedHooks == null) checkedHooks = checkedInstanceHooks(instantiationOf(ctx));
		const hook = checkedHooks.get(instanceHookKey(syms[i].modulePath, syms[i].name));
		if (hook != null && hook != syms[i]) {
			const moved = sameIdentity(syms[i], hook);
			if (moved != "") throw new Error(`internal: lowered unit of ${modPath} reads the instance hook ${name} back with another ${moved}`);
			p.adoptSym.push(i);
			p.adoptSymShell.push(syms[i]);
			if (full) u.objs.shellOfSym.set(hook, syms[i]);
			syms[i] = hook;
		}
		if (!reg.homes.homeSym(name, syms[i])) throw new Error(`internal: lowered unit of ${modPath} claims ${name} twice`);
		if (log != null) log.push(`s\t${name}`);
		if (stageT || full) noteSymClaim(reg, syms[i], name);
	}
	flowStop(`${flowOf}.names.claimedSyms`, fClaimSyms);
	const fClaimTypes = flowStart();
	const wrappersRead = new HashSet<string>();
	const wrapperAt: int32[] = [];
	const wrapperShell: Type[] = [];
	const routineAt: int32[] = [];
	const routineShell: Type[] = [];
	for (let k = 0; k < p.claimedTypes.length; k += 1) {
		const i = p.claimedTypes[k];
		const name = p.claimedTypeNames[k];
		if (i < 0 || i >= types.length) throw new Error(`internal: lowered unit of ${modPath} claims a type outside it`);
		if (name.startsWith(PLAIN_WRAPPER_NAME)) {
			if (wrappersRead.has(name)) continue;
			wrappersRead.add(name);
		}
		if (!name.startsWith("@")) {
			const live = reg.homes.typesByName.get(name);
			if (live != null && live != types[i] && (reg.fnTypeName.get(live) == name || name.startsWith(PLAIN_WRAPPER_NAME))) {
				const moved = sameTypeIdentity(types[i], live);
				if (moved != "") throw new Error(`internal: lowered unit of ${modPath} reads the type ${name} back with another ${moved}`);
				p.adoptType.push(i);
				p.adoptTypeShell.push(types[i]);
				if (name.startsWith(PLAIN_WRAPPER_NAME)) {
					wrapperAt.push(i);
					wrapperShell.push(types[i]);
				} else {
					routineAt.push(i);
					routineShell.push(types[i]);
				}
				types[i] = live;
				continue;
			}
			reg.homes.typesByName.set(name, types[i]);
			if (log != null) log.push(`t\t${name}`);
			if (stageT || full) noteTypeClaim(reg, types[i], name);
			continue;
		}
		if (full && reg.homes.typesByName.has(name)) {
			const live = reg.homes.typesByName.get(name)!;
			const moved = sameTypeIdentity(types[i], live);
			if (moved != "") throw new Error(`internal: lowered unit of ${modPath} reads the claim ${name} back with another ${moved}`);
			if (live != types[i]) {
				p.adoptType.push(i);
				p.adoptTypeShell.push(types[i]);
				if (u.objs.typeWellKnown[i] < 0) types[i] = live;
			}
			continue;
		}
		if (!reg.homes.homeType(name, types[i])) throw new Error(`internal: lowered unit of ${modPath} claims ${name} twice`);
		if (log != null) log.push(`t\t${name}`);
		if (stageT || full) noteTypeClaim(reg, types[i], name);
	}
	flowStop(`${flowOf}.names.claimedTypes`, fClaimTypes);
	if (wrapperAt.length > 0 || routineAt.length > 0) u.objs.onNamesResolved = (): void => {
		keepWrappersOfOtherObjects(types, u.objs, wrapperAt, wrapperShell);
		keepKeyedRoutineTypes(types, u.objs, routineAt, routineShell, p.keptTypes, flowOf);
	};
	return p;
}

// A wrapper read under the name of one another unit wrote is that unit's object only when it wraps the very objects this unit's row names, as the checker interns a wrapper by the object it wraps; otherwise the row keeps its own object, and a wrapper of it in turn.
function keepWrappersOfOtherObjects(types: Type[], objs: RowReader, at: int32[], shells: Type[]): void {
	let moved = true;
	while (moved) {
		moved = false;
		for (let k = 0; k < at.length; k += 1) {
			if (types[at[k]] == shells[k] || objs.rowLinksAre(at[k], types[at[k]])) continue;
			types[at[k]] = shells[k];
			moved = true;
		}
	}
}

// A routine type read under its symbol's key is the one object the checker made for that symbol: a unit whose row names other objects for its parts links that row into the row's own shell, and the object takes from it only the parts whose content differs (`takeChangedParts`), since a pass lowering the symbol's module rewrites them in a cold build.
function keepKeyedRoutineTypes(types: Type[], objs: RowReader, at: int32[], shells: Type[], kept: HashSet<Type>, flowOf: string): void {
	for (let k = 0; k < at.length; k += 1) {
		const live = types[at[k]];
		if (live == shells[k] || objs.rowLinksAre(at[k], live) || objs.shellOfType.has(live)) continue;
		objs.shellOfType.set(live, shells[k]);
		kept.add(live);
		flowTally(`${flowOf}.keyedRoutine.kept`, 1);
	}
}

// The object keeps each part of the same content as the unit's, so one build holds one object per content, and takes the unit's part where a pass rewrote it, as the cold build holds it.
function takeChangedParts(live: Type, shell: Type): void {
	const pick = (own: Type | null, read: Type | null): Type | null => own != null && read != null && own != read && claimedTypeIdentity(own) == claimedTypeIdentity(read) ? own : read;
	const children = live.typeChildren;
	const held = live.heldFields;
	const typeReturn = live.typeReturn;
	const typeExtra = live.typeExtra;
	const readonlyView = live.readonlyView;
	const mutableView = live.mutableView;
	const typeParamDefault = live.typeParamDefault;
	const typeInst = live.typeInst;
	const ownedType = live.ownedType;
	const plainType = live.plainType;
	copyLinkedType(live, shell);
	if (children.length == live.typeChildren.length) for (let j = 0; j < children.length; j += 1) live.typeChildren[j] = pick(children[j], live.typeChildren[j])!;
	if (held != null && live.heldFields != null && held.length == live.heldFields.length) for (let j = 0; j < held.length; j += 1) live.heldFields[j] = pick(held[j], live.heldFields[j])!;
	live.typeReturn = pick(typeReturn, live.typeReturn);
	live.typeExtra = pick(typeExtra, live.typeExtra);
	live.readonlyView = pick(readonlyView, live.readonlyView);
	live.mutableView = pick(mutableView, live.mutableView);
	live.typeParamDefault = pick(typeParamDefault, live.typeParamDefault);
	live.typeInst = pick(typeInst, live.typeInst);
	live.ownedType = pick(ownedType, live.ownedType);
	live.plainType = pick(plainType, live.plainType);
}

function declaresRoutineOrType(kind: NodeKind): boolean {
	return kind == NodeKind.FunctionDecl || kind == NodeKind.MethodDecl || kind == NodeKind.ConstructorDecl || kind == NodeKind.ClassDecl || kind == NodeKind.StructDecl
		|| kind == NodeKind.InterfaceDecl || kind == NodeKind.EnumDecl || kind == NodeKind.VariableDecl || kind == NodeKind.TypeAliasDecl || kind == NodeKind.ActorDecl;
}

function linkUnit(p: OpenUnit, reg: LoweredHomes): void {
	const modPath = p.modPath;
	const u = p.u;
	const flowOf = p.stageT ? "t.link" : "a.link";
	const fMissing = flowStart();
	missingNames(modPath, u, reg);
	flowStop(`${flowOf}.missing`, fMissing);
	const fTs = flowStart();
	if (!u.objs.linkTypesAndSymbols()) throw new Error(`internal: lowered unit of ${modPath}: a type or symbol row does not link${u.objs.missing != "" ? ` (${u.objs.missing})` : ""}`);
	flowStop(`${flowOf}.typesAndSymbols`, fTs);
	if (u.objs.deferNodes) return;
	const fNodes = flowStart();
	const linked = u.objs.linkNodes(u.rd);
	flowStop(`${flowOf}.nodes`, fNodes);
	if (!linked) throw new Error(`internal: lowered unit of ${modPath}: a node row does not link (first bad: node ${u.objs.badNode} of kind ${u.objs.badNode >= 0 ? u.objs.nodes[u.objs.badNode].kind.toString() : "?"})`);
}

function applyUnit(p: OpenUnit): void {
	const modPath = p.modPath;
	const u = p.u;
	const syms = u.objs.syms;
	for (let k = 0; k < p.adoptSym.length; k += 1) {
		const live = syms[p.adoptSym[k]];
		const shell = p.adoptSymShell[k];
		live.nativeName = shell.nativeName;
		live.exportName = shell.exportName;
		live.codegenDecl = shell.codegenDecl;
		live.errorReason = shell.errorReason;
		live.headerPath = shell.headerPath;
		live.jsModulePath = shell.jsModulePath;
		live.overloadIdx = shell.overloadIdx;
		live.builtinKind = shell.builtinKind;
		live.location = shell.location;
		live.state = shell.state;
		live.symFlags = withLiveConstVerdict(live, shell.symFlags);
		live.mutatedParams = shell.mutatedParams;
		live.sunkParams = shell.sunkParams;
		live.duVariantSlot = shell.duVariantSlot;
		live.fieldDecoratorNames = shell.fieldDecoratorNames;
		live.metaKeys = shell.metaKeys;
		live.nonisolatedFields = shell.nonisolatedFields;
		if (u.objs.shellOfSym.has(live)) copyLinkedSym(live, shell);
	}
	for (let k = 0; k < p.lateAt.length; k += 1) {
		if (p.lateAt[k] < 0 || p.lateAt[k] >= syms.length) throw new Error(`internal: lowered unit of ${modPath} adds flags to a symbol outside it`);
		for (const f of p.lateFlags[k]) syms[p.lateAt[k]].symFlags = syms[p.lateAt[k]].symFlags.incl(f as SymbolFlag);
	}
	for (let k = 0; k < p.adoptType.length; k += 1) {
		const live = u.objs.types[p.adoptType[k]];
		const shell = p.adoptTypeShell[k];
		live.typeValue = shell.typeValue;
		live.callConv = shell.callConv;
		live.typeFlags = live.typeFlags.has(TypeFlag.OpenClass) ? shell.typeFlags.incl(TypeFlag.OpenClass) : shell.typeFlags.excl(TypeFlag.OpenClass);
		live.typeNames = shell.typeNames;
		live.optionalFields = shell.optionalFields;
		live.readonlyFields = shell.readonlyFields;
		if (p.keptTypes.has(live)) takeChangedParts(live, u.objs.shellOfType.get(live)!);
		else if (u.objs.shellOfType.has(live)) copyLinkedType(live, shell);
	}
	const adopted = new HashSet<int32>();
	for (const i of p.adoptSym) adopted.add(i);
	const fresh = new HashSet<Symbol>();
	for (let i = 0; i < p.nameTexts.length; i += 1) if (!adopted.has(i as int32)) fresh.add(syms[i]);
	const rewritten = new HashSet<Symbol>();
	for (const i of p.adoptSym) rewritten.add(syms[i]);
	if (!p.stageT && p.deferred) {
		p.pendingFresh = fresh;
		p.pendingRewritten = rewritten;
	} else if (!p.stageT) treeDeclNodes(u.objs.nodes, fresh, rewritten);
	if (p.stageT && !p.deferred) for (let k = 0; k + 1 < p.declPairs.length; k += 2) syms[p.declPairs[k]].declNode = u.objs.nodes[p.declPairs[k + 1]];
	restoreNameIds(p);
	p.applied = true;
}

function treeDeclNodes(nodes: Node[], fresh: HashSet<Symbol>, rewritten: HashSet<Symbol>): void {
	for (const n of nodes) {
		if (!declaresRoutineOrType(n.kind)) continue;
		const s = n.resolvedSym;
		if (s == null) continue;
		if (fresh.has(s)) {
			fresh.delete(s);
			s.declNode = n;
		} else if (rewritten.has(s)) {
			rewritten.delete(s);
			if (s.declNode != null && s.declNode.kind != n.kind) s.declNode = n;
		}
	}
}

// A symbol of the unit that this build did not hold gets the name id of its text; one it held must already have that id.
function restoreNameIds(p: OpenUnit): void {
	const modPath = p.modPath;
	const syms = p.u.objs.syms;
	const cache = p.ctx.table.identCache;
	const adopted = new HashSet<int32>();
	for (const i of p.adoptSym) adopted.add(i);
	for (let i = 0; i < p.nameTexts.length; i += 1) {
		if (adopted.has(i as int32) || syms[i].nameId > 0) {
			const held = syms[i].nameId > 0 ? identName(cache, syms[i].nameId) : "";
			if (held != p.nameTexts[i]) throw new Error(`internal: lowered unit of ${modPath} reads symbol '${syms[i].name}' back with the name id of '${p.nameTexts[i]}', not '${held}'`);
		} else if (p.nameTexts[i] != "") syms[i].nameId = getIdentId(cache, p.nameTexts[i]);
	}
}

function unitPub(p: OpenUnit): LoadedLowered {
	const modPath = p.modPath;
	const u = p.u;
	const syms = u.objs.syms;
	const out = new LoadedLowered();
	out.modPath = modPath;
	out.tree = p.root;
	for (let i = 0; i < p.opKeys.length; i += 1) {
		const at = p.opSyms[i];
		if (at < 0 || at >= syms.length) throw new Error(`internal: lowered unit of ${modPath} lifts an operation on a symbol outside it`);
		out.pub.ops.push({ key: p.opKeys[i], sym: syms[at], canon: p.opCanon[i], seeded: p.opSeeded[i] });
	}
	out.pub.diagnostics = p.diagnostics;
	out.pub.asyncHits = p.asyncHits;
	out.pub.offers = p.offers;
	out.pub.ctxTexts = p.ctxTexts;
	out.pub.seededNames = p.seededNames;
	let at = 0;
	for (let kind = 0; kind < 3; kind += 1) {
		for (let i = 0; i < p.offers.keys[kind].length; i += 1) {
			if (p.offers.decode != null) break;
			if (lowerNodeDigest(p.offers.bodies[kind][i]) != p.offerDigests[at]) throw new Error(`internal: lowered unit of ${modPath} reads the offered body '${p.offers.keys[kind][i]}' back as another tree`);
			at += 1;
		}
	}
	for (let i = 0; i < p.flagBinding.length; i += 1) {
		if (p.flagBinding[i] < 0 || p.flagBinding[i] >= syms.length || p.flagSym[i] < 0 || p.flagSym[i] >= syms.length) throw new Error(`internal: lowered unit of ${modPath} makes a module flag on a symbol outside it`);
		out.pub.flagBindings.push(syms[p.flagBinding[i]]);
		out.pub.flagSyms.push(syms[p.flagSym[i]]);
	}
	out.pub.headOps = p.headOps;
	out.pub.tempCounter = p.tempCounter;
	for (const i of p.duAt) {
		if (i < 0 || i >= u.objs.types.length) throw new Error(`internal: lowered unit of ${modPath} registers a union variant outside it`);
		out.pub.duVariants.push(u.objs.types[i]);
	}
	out.pub.duHead = p.duHead;
	if (p.heldAt.length % 2 != 0) throw new Error(`internal: lowered unit of ${modPath} carries an odd number of held-slot types`);
	for (let i = 0; i < p.heldAt.length; i += 2) {
		if (p.heldAt[i] < 0 || p.heldAt[i] >= u.objs.types.length || p.heldAt[i + 1] < 0 || p.heldAt[i + 1] >= u.objs.types.length) throw new Error(`internal: lowered unit of ${modPath} notes a held-slot type outside it`);
		out.pub.heldNotes.push({ slot: u.objs.types[p.heldAt[i]], held: u.objs.types[p.heldAt[i + 1]] });
	}
	out.pub.heldHead = p.heldHead;
	out.pub.flagTexts = p.flagTexts;
	out.pub.textsHead = p.textsHead;
	out.pub.mints = p.mints;
	out.pub.mintsHead = p.mintsHead;
	out.pub.tails = p.tails;
	out.pub.anCtxTexts = p.anCtxTexts;
	out.pub.full = p.tails.length > 0;
	for (let i = 0; i < p.contractFn.length; i += 1) {
		const holders: (Type | null)[] = [];
		for (const h of p.contractHolders[i]) {
			if (h >= u.objs.types.length) throw new Error(`internal: lowered unit of ${modPath} holds a contract slot in a type outside it`);
			holders.push(h < 0 ? null : u.objs.types[h]);
		}
		const fn = p.contractFn[i];
		const clone = p.contractClone[i];
		if (fn < 0 || fn >= syms.length || clone >= syms.length) throw new Error(`internal: lowered unit of ${modPath} states a contract on a symbol outside it`);
		out.pub.contracts.push({ fn: syms[fn], clone: clone < 0 ? null : syms[clone], params: p.contractParams[i], slots: p.contractSlots[i], holders });
	}
	const symOf = (at: int32): Symbol => {
		if (at < 0 || at >= syms.length) throw new Error(`internal: lowered unit of ${modPath} states a fact on a symbol outside it`);
		return syms[at];
	};
	const typesOf = (ats: int32[]): (Type | null)[] => ats.map((at: int32): Type | null => {
		if (at >= u.objs.types.length) throw new Error(`internal: lowered unit of ${modPath} states a fact on a type outside it`);
		return at < 0 ? null : u.objs.types[at];
	});
	for (const g of p.factGlobals) out.pub.factGlobals.push(symOf(g));
	out.pub.factGlobalFrees = p.factGlobalFrees;
	for (const c of p.factRows) {
		const edgeReads: Type[] = [];
		for (const t of typesOf(c.edgeReads)) {
			if (t == null) throw new Error(`internal: lowered unit of ${modPath} states an edge read of no type`);
			edgeReads.push(t!);
		}
		const storage = c.storage.map((path: StoredPath): StoragePath => ({
			param: path.param, thisFirst: path.thisFirst, steps: path.steps, types: typesOf(path.types),
			indexes: path.indexes.map((at: int32): Node | null => {
				if (at >= u.objs.nodes.length) throw new Error(`internal: lowered unit of ${modPath} states a storage index outside it`);
				return at < 0 ? null : u.objs.nodes[at];
			}),
		}));
		out.pub.facts.push({
			sym: symOf(c.sym), construction: c.construction, digest: c.digest, flags: c.flags, refParamWrites: c.refParamWrites, refParamElementWrites: c.refParamElementWrites,
			slots: c.slots, holders: typesOf(c.holders), paramCalls: c.paramCalls.map((at: int32): Symbol => symOf(at)), edgeReads, refTargets: typesOf(c.refTargets),
			retained: c.retained, views: c.views, viewHolders: typesOf(c.viewHolders), storage,
		});
	}
	return out;
}


// Reading a full unit among the other units: its own names are homed, and linking waits until every unit is read.
// A deferred unit holds its node rows unread until its tree is wanted.
export function openFullUnit(body: string, modPath: string, ctx: CheckerContext, reg: LoweredHomes, defer: boolean = false, nodeDir: string = ""): OpenUnit {
	const header = `${LOWERED_FULL_MAGIC}\nK\t${escapeP(unitModuleKey(modPath))}`;
	if (!body.startsWith(header)) throw new Error(`internal: the full unit text is not the one of ${modPath}`);
	const p = parseUnit(body, header.byteLength as int32, modPath, ctx, reg, false, true, defer, nodeDir);
	if (p.deferred && p.offerAt.length > 0) p.offers.decode = (): void => {
		materializeAnalysed(p, "offers");
	};
	return p;
}

export function factsNameNodes(p: OpenUnit): boolean {
	return p.factRows.some((c: StoredClaim): boolean => c.storage.some((path: StoredPath): boolean => path.indexes.some((at: int32): boolean => at >= 0)));
}

// The analysed tree of a unit read without its node rows, decoded when first wanted: its nodes are read and linked and the declarations its symbols name are set as at apply. True when this call decoded it.
export function materializeAnalysed(p: OpenUnit, why: string): boolean {
	if (!p.deferred) return false;
	const u = p.u;
	if (!loadNodes(p)) throw new Error(`internal: analysed unit of ${p.modPath}: a node row does not link when its tree is wanted (first bad: node ${u.objs.badNode})`);
	const nodes = u.objs.nodes;
	if (p.rootAt < 0 || p.rootAt >= nodes.length) throw new Error(`internal: analysed unit of ${p.modPath} roots its tree outside it`);
	p.root = nodes[p.rootAt];
	for (let i = 0; i < p.offerAt.length; i += 1) {
		if (p.offerAt[i] < 0 || p.offerAt[i] >= nodes.length) throw new Error(`internal: analysed unit of ${p.modPath} offers a body outside it`);
		const body = nodes[p.offerAt[i]];
		if (lowerNodeDigest(body) != p.offerDigests[i]) throw new Error(`internal: analysed unit of ${p.modPath} reads the offered body at node ${p.offerAt[i]} back as another tree`);
		p.offers.bodies[p.offerKinds[i]].push(body);
	}
	p.offers.decode = null;
	p.deferred = false;
	p.decodedFor = why;
	if (p.applied) treeDeclNodes(nodes, p.pendingFresh!, p.pendingRewritten!);
	p.pendingFresh = null;
	p.pendingRewritten = null;
	return true;
}

export function unresolvedNames(p: OpenUnit, reg: LoweredHomes): string[] {
	return unresolvedOf(p.u, reg);
}

export function linkOpenUnit(p: OpenUnit, reg: LoweredHomes): void {
	linkUnit(p, reg);
	restoreNameIds(p);
}

export function openUnitTypes(p: OpenUnit): Type[] {
	return p.u.objs.types;
}

export function settleOpenUnit(p: OpenUnit): void {
	p.u.objs.settleOwnTypes();
}

// Takes back the names a unit registered while the log held them from `from` on, so a unit that is not used leaves no name for another to resolve to.
export function forgetHomed(reg: LoweredHomes, from: int32, to: int32): void {
	const log = reg.homedLog;
	if (log == null) throw new Error("internal: names are forgotten from a log that was never kept");
	for (let i = from; i < to; i += 1) {
		const cols = log[i].split("\t");
		if (cols[0] == "s") {
			const s = reg.homes.symsByName.get(cols[1]);
			if (s != null) reg.symClaims.delete(s);
			reg.homes.symsByName.delete(cols[1]);
		} else {
			const t = reg.homes.typesByName.get(cols[1]);
			if (t != null) reg.typeClaims.delete(t);
			reg.homes.typesByName.delete(cols[1]);
		}
	}
}

export function applyOpenUnit(p: OpenUnit): void {
	applyUnit(p);
	p.u.objs.settleOwnTypes();
}

export function openUnitPub(p: OpenUnit): LoadedLowered {
	return unitPub(p);
}

function finishUnit(p: OpenUnit, reg: LoweredHomes): LoadedLowered {
	linkUnit(p, reg);
	applyUnit(p);
	return unitPub(p);
}

export function loadLoweredUnits(probed: ProbedUnits, mods: LoweredToLoad[]): LoadedLowered[] {
	if (probed.reason != "" || probed.texts.length != mods.length) throw new Error(`internal: lowered units loaded after their probe found ${probed.reason != "" ? probed.reason : `${probed.texts.length} units for ${mods.length} modules`}`);
	const reg = new LoweredHomes();
	for (const m of mods) homeChecked(reg, m.modPath, m.program);
	const open: OpenUnit[] = [];
	for (let i = 0; i < mods.length; i += 1) open.push(parseUnit(probed.texts[i], probed.headerEnds[i], mods[i].modPath, mods[i].ctx, reg, false));
	const out: LoadedLowered[] = [];
	for (const p of open) out.push(finishUnit(p, reg));
	return out;
}

const CENSUS_TABLES = ["held notes", "hook scans", "maybe types", "du variants", "checked defaults", "stored defaults", "routine flags", "routine flag texts", "dispatch registry", "instance hooks", "constructor variants", "local generics", "forward tables", "link state"];

export function loweredCensus(registry: DispatchRegistry): int32[] {
	const defaults = defaultsMark();
	return [heldNoteMark(), hookScanMark(registry.instantiation), maybeMark(), duVariantMark(), defaults.checked, defaults.stored, routineFlagMark(), routineFlagTextMark(), dispatchRegistryVersion(registry), hookChangeMark(registry.instantiation), ctorVariantRoutines().length as int32, localGenericCount(registry.instantiation), forwardTablesPending(), (linkFlags().size + linkObjects().size) as int32];
}

export function loweredCensusMoved(before: int32[], after: int32[]): string[] {
	const moved: string[] = [];
	for (let i = 0; i < CENSUS_TABLES.length; i += 1) if (before[i] != after[i]) moved.push(`${CENSUS_TABLES[i]} ${before[i]}->${after[i]}`);
	return moved;
}

// A unit carries the union variants, held-slot notes and routine flag texts its head and tail registered, so those three tables are not a reason to refuse one.
export function loweredCensusTables(before: int32[], after: int32[], carried: boolean): string[] {
	const moved: string[] = [];
	for (let i = 0; i < CENSUS_TABLES.length; i += 1) {
		if (carried && (CENSUS_TABLES[i] == "du variants" || CENSUS_TABLES[i] == "held notes" || CENSUS_TABLES[i] == "routine flag texts")) continue;
		if (before[i] != after[i]) moved.push(CENSUS_TABLES[i]);
	}
	return moved;
}

export function loweredCtxTexts(ctx: CheckerContext): string[] {
	return [ctx.includeDirectives, ctx.compileDirectives, ctx.compilerFlags];
}

export function loweredCtxAdded(before: string[], ctx: CheckerContext): string[] {
	const after = loweredCtxTexts(ctx);
	const added: string[] = [];
	for (let i = 0; i < after.length; i += 1) {
		if (!after[i].startsWith(before[i])) throw new Error(`internal: the transform of ${ctx.modulePath} rewrote context text ${i} instead of appending to it, so a unit cannot carry it`);
		added.push(after[i].slice(before[i].byteLength, after[i].byteLength));
	}
	return added;
}

export function applyLoweredCtxTexts(ctx: CheckerContext, added: string[]): void {
	if (added.length != 3) throw new Error(`internal: a lowered unit of ${ctx.modulePath} carries ${added.length} context texts, expected 3`);
	ctx.includeDirectives = ctx.includeDirectives + added[0];
	ctx.compileDirectives = ctx.compileDirectives + added[1];
	ctx.compilerFlags = ctx.compilerFlags + added[2];
}

const CTX_WATCHED = ["jsImportRegistry", "generatedInstances", "pendingLocalTypeDecls", "liftedLocalTypeDecls", "runtimeConverters", "outOfTree", "procInstCache", "typeInstCache", "macroConverters", "instantiationSites", "disambTable", "localTypeNames", "interf", "importSet", "usedImports", "adoptedDecls", "boundIdents", "expansionFriends", "converterTargetTypes", "flowNodes", "staticBlockPending"];

export function loweredCtxWatch(ctx: CheckerContext): int32[] {
	return [ctx.jsImportRegistry.length as int32, ctx.generatedInstances.length as int32, ctx.pendingLocalTypeDecls.length as int32, ctx.liftedLocalTypeDecls.length as int32, ctx.runtimeConverters.length as int32, ctx.outOfTree.length as int32, ctx.procInstCache.size as int32, ctx.typeInstCache.size as int32, ctx.macroConverters.length as int32, ctx.instantiationSites.length as int32, ctx.disambTable.size as int32, ctx.localTypeNames.size as int32, ctx.interf.length as int32, ctx.importSet.size as int32, ctx.usedImports.size as int32, ctx.adoptedDecls.size as int32, ctx.boundIdents.size as int32, ctx.expansionFriends.size as int32, ctx.converterTargetTypes.size as int32, ctx.flowNodes.length as int32, ctx.staticBlockPending.length as int32];
}

export function loweredCtxMoved(before: int32[], after: int32[], into: HashMap<string, int32>): void {
	for (let i = 0; i < CTX_WATCHED.length; i += 1) if (before[i] != after[i]) into.set(CTX_WATCHED[i], (into.get(CTX_WATCHED[i]) ?? 0) + 1);
}

// Stage T: a module's tree as its transform tail leaves it, read back before any analysis runs.

export function stageTStem(dir: string, modPath: string, key: string): string {
	return `${dir}/${hashContent(unitModuleKey(modPath))}.${key.substring(0, 24)}`;
}

function stageTFile(dir: string, modPath: string, key: string): string {
	return `${stageTStem(dir, modPath, key)}.lt`;
}

export function loweredTextId(text: string): string {
	return sha256Hex(text.asBytes());
}

export class UnitProbe {
	reason: string = "";
	dir: string = "";
	apart: boolean = false;
	text: string = "";
	headerEnd: int32 = 0;
	reads: string[][] = [];
	refs: string[][] = [];
	needs: string[] = [];
	refused: string = "";
	late: string[][] = [];
}

export function probeStageT(dir: string, modPath: string, expected: LoweredGuard, lazyNodes: boolean = false): UnitProbe {
	const probe = new UnitProbe();
	probe.dir = dir;
	const file = stageTFile(dir, modPath, expected.key);
	if (!exists(file)) {
		probe.reason = "no unit";
		return probe;
	}
	const fRead = flowStart();
	const read = readFile(file);
	flowStop("t.file.read", fRead);
	if (!read.ok) {
		probe.reason = "unreadable";
		return probe;
	}
	const fSeal = flowStart();
	const sealed = checkedRowPayload(read.value);
	flowStop("t.file.seal", fSeal);
	if (sealed == null) {
		probe.reason = "payload checksum";
		return probe;
	}
	flowTally("t.file.bytes", sealed.byteLength);
	const fHeader = flowStart();
	const text = sealed;
	const want = [LOWERED_T_MAGIC, `K\t${escapeP(unitModuleKey(modPath))}`, `G\tsource\t${expected.source}`, `G\tconfig\t${escapeP(expected.config)}`, `G\tcompiler\t${escapeP(expected.compiler)}`, `G\tkey\t${expected.key}`];
	const which = ["format", "module path", "module source", "config", "compiler", "key"];
	let at = 0;
	for (let k = 0; k < want.length; k += 1) {
		const stop = text.indexOf("\n", at);
		const line = stop < 0 ? text.substring(at) : text.substring(at, stop);
		if (line != want[k]) {
			probe.reason = which[k];
			return probe;
		}
		at = stop < 0 ? text.length : stop + 1;
	}
	while (at < text.length) {
		const stop = text.indexOf("\n", at);
		const line = stop < 0 ? text.substring(at) : text.substring(at, stop);
		if (line.startsWith("R\t")) {
			const cols = line.substring(2).split("\t");
			if (cols.length != 3) throw new Error(`internal: lowered unit of ${modPath} has a malformed read row`);
			probe.reads.push([unescapeP(cols[0]), unescapeP(cols[1]), unescapeP(cols[2])]);
		} else if (line.startsWith("S\t")) {
			const cols = line.substring(2).split("\t");
			if (cols.length != 3) throw new Error(`internal: lowered unit of ${modPath} has a malformed owner row`);
			probe.refs.push([unescapeP(cols[0]), unescapeP(cols[1]), unescapeP(cols[2])]);
		} else if (line.startsWith("W\t")) probe.needs.push(unescapeP(line.substring(2)));
		else if (line.startsWith("Z\t")) probe.refused = unescapeP(line.substring(2));
		else break;
		at = stop < 0 ? text.length : stop + 1;
	}
	let tail = text.length;
	while (tail > 0) {
		const start = text.lastIndexOf("\n", tail - 1);
		const line = text.substring(start + 1, tail);
		if (!line.startsWith("Y\t")) break;
		const cols = line.split("\t");
		if (cols.length != 3) throw new Error(`internal: lowered unit of ${modPath} has a malformed late row`);
		probe.late.push([cols[1], cols[2]]);
		tail = start < 0 ? 0 : start;
	}
	probe.text = text;
	probe.headerEnd = (at > 0 ? at - 1 : 0) as int32;
	flowStop("t.file.header", fHeader);
	if (lazyNodes && !nodesEagerOn()) probe.apart = true;
	else {
		const joined = joinNodes(dir, probe.text);
		probe.text = joined.text;
		probe.reason = joined.why;
	}
	return probe;
}

// The symbols a unit whose tree is not decoded lists as its top-level routines and owner types, or null when its stored unit does not list them.
export function deferredTopSymbols(p: OpenUnit): Symbol[][] | null {
	if (p.topRoutines == null || p.topOwners == null) return null;
	const syms = p.u.objs.syms;
	const at = (k: int32): Symbol => {
		if (k < 0 || k >= syms.length) throw new Error(`internal: lowered unit of ${p.modPath} lists a top-level declaration outside it`);
		return syms[k];
	};
	return [p.topRoutines!.map(at), p.topOwners!.map(at)];
}

// The unit's tree, decoded when first wanted: its node rows are read and linked, the declarations its symbols name are set, and its offered bodies are taken. True when this call decoded it.
export function materializeStageT(p: OpenUnit): boolean {
	if (!p.deferred) return false;
	const u = p.u;
	if (!loadNodes(p)) throw new Error(`internal: lowered unit of ${p.modPath}: a node row does not link when its tree is wanted (first bad: node ${u.objs.badNode})`);
	const nodes = u.objs.nodes;
	if (p.rootAt < 0 || p.rootAt >= nodes.length) throw new Error(`internal: lowered unit of ${p.modPath} roots its tree outside it`);
	p.root = nodes[p.rootAt];
	for (let i = 0; i < p.offerAt.length; i += 1) {
		if (p.offerAt[i] < 0 || p.offerAt[i] >= nodes.length) throw new Error(`internal: lowered unit of ${p.modPath} offers a body outside it`);
		const body = nodes[p.offerAt[i]];
		if (lowerNodeDigest(body) != p.offerDigests[i]) throw new Error(`internal: lowered unit of ${p.modPath} reads the offered body at node ${p.offerAt[i]} back as another tree`);
		p.offers.bodies[p.offerKinds[i]].push(body);
	}
	p.deferred = false;
	if (p.applied) for (let k = 0; k + 1 < p.declPairs.length; k += 2) u.objs.syms[p.declPairs[k]].declNode = nodes[p.declPairs[k + 1]];
	return true;
}

export function openStageT(probe: UnitProbe, modPath: string, ctx: CheckerContext, reg: LoweredHomes, defer: boolean = false): OpenUnit {
	const p = parseUnit(probe.apart && !defer ? wholeAtOpen(probe.dir, probe.text, modPath) : probe.text, probe.headerEnd, modPath, ctx, reg, true, false, defer, probe.dir);
	for (const row of probe.late) {
		p.lateAt.push(parseInt(row[0]) as int32);
		const flags: int32[] = [];
		for (const f of row[1].split(",")) if (f != "") flags.push(parseInt(f) as int32);
		p.lateFlags.push(flags);
	}
	linkUnit(p, reg);
	if (p.deferred && p.topRoutines == null) {
		materializeStageT(p);
		p.decodedFor = "no top-level list";
	}
	if (p.deferred && p.offerAt.length > 0) p.offers.decode = (): void => {
		if (materializeStageT(p)) p.decodedFor = "offers";
	};
	return p;
}

export function stageTPub(p: OpenUnit): LoadedLowered {
	return unitPub(p);
}

export function stageTApply(p: OpenUnit): void {
	applyUnit(p);
}

export function writeStageT(dir: string, modPath: string, key: string, text: string): void {
	const made = ensureDir(dir);
	if (!made.ok) throw new Error(`internal: the lowered unit directory ${dir} cannot be made`);
	publishSplitUnit(dir, stageTFile(dir, modPath, key), modPath, text);
}

const NODE_FILE_EXT = ".ln";
const NODE_MARK = "\nV\t";

function nodeFile(dir: string, digest: string): string {
	return `${dir}/${digest}${NODE_FILE_EXT}`;
}

// Whether a unit's node rows are read and verified when the unit is probed, which makes a bad node file a miss at plan time: the restarted build, a verify mode and a session that cannot restart read them so.
export function nodesEagerOn(): boolean {
	return env.get("MSC_LOWER_NODES_EAGER") == "1" || env.get("MSC_IC_VERIFY") == "1" || env.get("MSC_LOWER_A_PROBE_VERIFY") == "1" || env.get("MSC_LOWER_A_ROUNDTRIP") == "1";
}

// How many times this build was started again because a node file failed when a tree was decoded: 0 or 1.
export function nodesRestarted(): int32 {
	return env.get("MSC_LOWER_NODES_RESTARTED") == "1" ? 1 : 0;
}

export class SplitUnit {
	head: string = "";
	nodes: string = "";
	digest: string = "";
	count: int32 = 0;
}

// A unit's text with its node rows replaced by one marker row, `V`, naming their count and the digest of the rows; a unit with no node rows is its own head.
export function splitNodes(text: string): SplitUnit {
	const out = new SplitUnit();
	out.head = text;
	const mark = text.byteIndexOf("\nN\t");
	if (mark < 0) return out;
	const b = text.asBytes();
	const n = b.length as int32;
	const start = mark + 1;
	let pos = start;
	let end = start;
	while (pos + 1 < n && b[pos] == 78 && b[pos + 1] == 9) {
		const nl = text.byteIndexOf("\n", pos);
		end = nl < 0 ? n : nl;
		out.count += 1;
		pos = nl < 0 ? n : nl + 1;
	}
	if (end < n && text.byteIndexOf("\nN\t", end) >= 0) throw new Error("internal: the node rows of a unit are not one run");
	out.nodes = text.byteSlice(start, end);
	out.digest = sha256Hex(out.nodes.asBytes());
	out.head = `${text.byteSlice(0, start)}V\t${out.count}\t${out.digest}${text.byteSlice(end, n)}`;
	return out;
}

// The node rows go first, to a file named by their digest, so a head that names one finds it whole; a head of another write names another file.
export function publishNodeFile(dir: string, modPath: string, split: SplitUnit): void {
	if (!publishRows(nodeFile(dir, split.digest), split.nodes)) throw new Error(`internal: the node rows of the lowered unit of ${modPath} cannot be written`);
}

function publishSplitUnit(dir: string, file: string, modPath: string, text: string): void {
	const split = splitNodes(text);
	if (split.count > 0) publishNodeFile(dir, modPath, split);
	publishUnitFile(file, modPath, split.head);
}

export class NodeText {
	text: string = "";
	why: string = "";
}

// The node rows of a file named by their digest, read and checked against it before any row is looked at: the file's own seal holds, and the seal is that digest, so the file is the one the head names and no other write's.
export function readNodeText(dir: string, digest: string): NodeText {
	const out = new NodeText();
	if (digest.byteLength != 64) throw new Error(`internal: a unit's node marker names '${digest}', which is not a sha256 digest`);
	const file = nodeFile(dir, digest);
	if (!exists(file)) {
		out.why = "node rows missing";
		return out;
	}
	const fRead = flowStart();
	const read = readFile(file);
	flowStop("n.file.read", fRead);
	if (!read.ok) {
		out.why = "node rows unreadable";
		return out;
	}
	const fSeal = flowStart();
	const body = checkedRowPayload(read.value);
	flowStop("n.file.seal", fSeal);
	if (body == null) {
		out.why = "node rows payload checksum";
		return out;
	}
	if (read.value.byteSlice(read.value.byteLength - digest.byteLength, read.value.byteLength) != digest) {
		out.why = "node rows of another write";
		return out;
	}
	flowTally("n.file.bytes", body.byteLength);
	out.text = body;
	return out;
}

export class JoinedText {
	text: string = "";
	digest: string = "";
	why: string = "";
}

// The text a unit had before its node rows were set apart, or why they cannot be read; a text with no marker row is returned as it is.
export function joinNodes(dir: string, head: string): JoinedText {
	const out = new JoinedText();
	out.text = head;
	const at = head.byteIndexOf(NODE_MARK);
	if (at < 0) return out;
	const start = at + 1;
	const nl = head.byteIndexOf("\n", start);
	const end = nl < 0 ? head.byteLength : nl;
	const cols = head.byteSlice(start, end).split("\t");
	if (cols.length != 3) throw new Error(`internal: a unit's node marker row holds ${cols.length} columns, expected 3`);
	out.digest = cols[2];
	const got = readNodeText(dir, cols[2]);
	if (got.why != "") {
		out.why = got.why;
		return out;
	}
	out.text = `${head.byteSlice(0, start)}${got.text}${head.byteSlice(end, head.byteLength)}`;
	return out;
}

let nodeMissHook: ((modPath: string, why: string) => void) | null = null;

// The build's answer to a node file that fails after planning: it starts the build again and does not return.
export function onNodeSectionMiss(hook: (modPath: string, why: string) => void): void {
	nodeMissHook = hook;
}

function nodeSectionMiss(modPath: string, why: string): void {
	if (nodeMissHook != null) nodeMissHook!(modPath, why);
	throw new Error(`internal: the node rows of the lowered unit of ${modPath} fail when its tree is wanted (${why}) and this build cannot start again`);
}

function wholeAtOpen(dir: string, head: string, modPath: string): string {
	const joined = joinNodes(dir, head);
	if (joined.why != "") nodeSectionMiss(modPath, joined.why);
	return joined.text;
}

// The deferred nodes of an open unit, read and linked; a unit with its node rows apart reads their file here.
function loadNodes(p: OpenUnit): boolean {
	const u = p.u;
	if (u.objs.nodeDigest == "") return u.objs.materializeNodes(u.rd);
	const got = readNodeText(p.nodeDir, u.objs.nodeDigest);
	if (got.why != "") nodeSectionMiss(p.modPath, got.why);
	return u.objs.materializeNodesFrom(got.text);
}

export function publishUnitFile(file: string, modPath: string, text: string): void {
	if (!publishRows(file, text)) throw new Error(`internal: the lowered unit of ${modPath} cannot be written`);
}

// The operations the checker made, which no checked tree names, so a unit that declares one finds the symbol the rest of the build holds.
export function homeCheckerOps(reg: LoweredHomes, syms: Symbol[]): void {
	const twice = reg.homes.homeSymbols(syms);
	if (twice != "") throw new Error(`internal: the operations the checker made define ${twice} twice${holdersOf(reg, twice, syms)}`);
}

// The function type of each routine the module defines is held under the routine's key from the start, so a unit that names it finds it before the module is lowered.
export function homeCheckedModule(reg: LoweredHomes, modPath: string, program: Node): void {
	const own = homeChecked(reg, modPath, program);
	const types: Type[] = [];
	for (const s of own) {
		const t = s.symbolType;
		if (!isKeyedAtHome(s) || t == null || t.kind != TypeKind.Function || t.sym == s || reg.fnTypeName.has(t)) continue;
		const name = `${symbolKey(s)}#2`;
		reg.homes.typesByName.set(name, t);
		reg.typeClaims.set(t, name);
		reg.fnTypeName.set(t, name);
		types.push(t);
	}
	reg.fnTypesOf.set(modPath, types);
}

// The reads of a module's head and tail that a unit records, as rows of the unit.
export function loweredReadRows(modPath: string): string[] {
	const rows: string[] = [];
	for (const row of lowerReadsOf(modPath)) {
		const first = row.indexOf("\t");
		const last = row.lastIndexOf("\t");
		const kind = row.substring(0, first);
		if (!UNIT_READ_KINDS.includes(kind)) continue;
		rows.push(`${escapeP(kind)}\t${escapeP(row.substring(first + 1, last))}\t${escapeP(row.substring(last + 1))}`);
	}
	return rows;
}

// A module whose unit cannot be loaded still records its key and reads, so the modules that import it can tell its output did not move.
export function stageTStub(modPath: string, guard: LoweredGuard, reads: string[], reason: string): string {
	const lines = [LOWERED_T_MAGIC, `K\t${escapeP(unitModuleKey(modPath))}`, `G\tsource\t${guard.source}`, `G\tconfig\t${escapeP(guard.config)}`, `G\tcompiler\t${escapeP(guard.compiler)}`, `G\tkey\t${guard.key}`];
	for (const row of reads) lines.push(`R\t${row}`);
	lines.push(`Z\t${escapeP(reason)}`);
	return lines.join("\n");
}
