import { ModuleGraph, findModule } from "../module/graph";
import { HookScan } from "./instantiationState";
import { hashContent } from "../utils/contentHash";
import { sha256, toHex } from "std/crypto/sha256";
import { flowAddMs } from "../compiler/flows";
import { ifaceDigest } from "../compiler/transam/digest";
import { TaQueryKind } from "../compiler/transam/revision";
import { MapEntry, createMapProvider, loadModuleGraph } from "../module/loader";
import { escapeP, joinCsv, startRow, closeOver, emitObjectRows, readObjectRow, linkTypesAndSymbols, linkNodes, HomeTable, DefinedNames, ownedSymCount, definedNames, homeDefined, homeSymbols, forgetDefined } from "./rowCodec";
import {
	UnitOut, UnitIn, StdUnitInput, StdUnitModule,
	fail, begin, end, putInt, putBool, putText, putTexts, putIntList, putSym, putType, putTypes, putNode, addExt, extRef, identRef,
	putExtensionMethods, putModuleExports, putModuleRecord, putContext,
	miss, row, close, getI32, getCount, getBool, getText, getTexts, getIntList, getSym, getType, getTypes, getNode, extAt, identAt,
	readExtensionMethods, readModuleExports, readModuleRecord, readContext,
	publishRows, checkedRowPayload,
} from "./stdUnit";
import { CheckerContext, ModuleExports, ExtensionRegistry, createContextWithCache, registerExtension, updateModuleExports, dispatchRecordMethod, startDispatchCapture, endDispatchCapture, moduleItemId, moduleItemPaths, errorCount, defaultCheckedAtDeclaration, DefaultsRows, DefaultsMark, defaultsMark, defaultsFrom, replayDefaults, routineFlagTextMark, routineFlagTextKeysFrom, prewarmRoutineFlagTexts } from "./context";
import { routineFlagMark, routineFlagKeysFrom, prewarmRoutineFlags, forgetImmutableModuleConst } from "./symbol";
import { wellKnownTypes, createMaybeType, MaybeEntry, maybeMark, maybeEntriesFrom, replayMaybeEntries, duVariantMark, duVariantsFrom, replayDuVariants, HeldNote, heldNoteMark, heldNotesFrom, replayHeldNotes } from "./types";
import { hookScanMark, hookScansFrom, replayHookScans, hookChangeMark, hookMayMark, instanceHookRows, localGenericCount, lookupModuleCtx, lookupModuleProgram } from "./instantiate";
import { CtorRow, ctorVariantRoutines, startCtorCapture, endCtorCapture } from "./ctorRoutine";
import { forwardTablesPending } from "./resolvePass";
import { KeyedOp, opMark, opsFrom, replayOps, opByKey, isTypeBoundOp } from "../codegen/c/types";
import { linkFlags, linkObjects } from "../utils/linkState";
import { DispatchRecords } from "./dispatchRegistry";
import { getIdentId } from "./idents";
import { importedExtensionRegistry, preludeContextFor } from "./checkPass";
import { TransAmDb, createTransAmDb, dbBindGraph, dbTypeCheck, dbFileTextOf, dbCheckRecord, dbCheckRecordMissing, dbRestoreCheck, dbHoldsCheck, dbExportsCollected } from "../compiler/transam/index";
import { Symbol, Type } from "../ast/node";
import { immutableModuleConsts, noteEffectsChecked } from "./effects";
import { globalCacheRoot } from "../utils/cachePaths";
import { markUsed, nowSeconds } from "../utils/stampDirs";
import { readFile } from "std/fs";
import { env } from "std/process";
import { compileTimeReadCount } from "../compiler/meta/compileTimeReads";
import { HostCapability, createHostRoutines, noteComptimeHostCall } from "../raiser/hostRegistry";

export class SegmentGroups {
	members: string[][] = [];
	keys: string[] = [];
	below: int32[][] = [];
	groupOf: HashMap<string, int32> = new HashMap<string, int32>();
}

class GroupWalk {
	graph: ModuleGraph;
	promotedBefore: HashMap<string, string[]> = new HashMap<string, string[]>();
	order: HashMap<string, int32> = new HashMap<string, int32>();
	low: HashMap<string, int32> = new HashMap<string, int32>();
	open: string[] = [];
	isOpen: HashSet<string> = new HashSet<string>();
	groups: string[][] = [];

	constructor(graph: ModuleGraph) {
		this.graph = graph;
		let promoted: string[] = [];
		for (const path of graph.loadOrder) {
			if (promoted.length > 0) this.promotedBefore.set(path, promoted);
			if (findModule(graph, path)?.extraPrelude == true) {
				promoted = [...promoted, path];
			}
		}
	}
}

function importedPaths(walk: GroupWalk, path: string): string[] {
	const out: string[] = [];
	const mod = findModule(walk.graph, path);
	if (mod == null) return out;
	for (const entry of mod.imports) {
		const target = entry.sourcePath;
		if (target != "" && findModule(walk.graph, target) != null) out.push(target);
	}
	const globals = walk.promotedBefore.get(path);
	if (globals != null) for (const target of globals) out.push(target);
	return out;
}

function visit(walk: GroupWalk, path: string): void {
	const index = walk.order.size as int32;
	walk.order.set(path, index);
	walk.low.set(path, index);
	walk.open.push(path);
	walk.isOpen.add(path);
	for (const target of importedPaths(walk, path)) {
		if (!walk.order.has(target)) {
			visit(walk, target);
			walk.low.set(path, Math.min(walk.low.get(path)!, walk.low.get(target)!));
		} else if (walk.isOpen.has(target)) {
			walk.low.set(path, Math.min(walk.low.get(path)!, walk.order.get(target)!));
		}
	}
	if (walk.low.get(path)! != index) return;
	const group: string[] = [];
	while (true) {
		const member = walk.open.pop()!;
		walk.isOpen.delete(member);
		group.push(member);
		if (member == path) break;
	}
	walk.groups.push(group);
}

function inLoadOrder(graph: ModuleGraph, group: string[]): string[] {
	const out: string[] = [];
	for (const path of graph.loadOrder) {
		if (group.includes(path)) out.push(path);
	}
	return out;
}

function textFingerprint(text: string): string {
	return sha256(text.asBytes()).toHex();
}

function groupKey(
	walk: GroupWalk,
	baseKey: string,
	group: string[],
	out: SegmentGroups,
): string {
	const own = out.keys.length as int32;
	const parts: string[] = [baseKey];
	const below: int32[] = [];
	const globalKeys: string[] = [];
	for (const path of [...group].sort()) {
		const mod = findModule(walk.graph, path)!;
		const imports: string[] = [];
		for (const entry of mod.imports) {
			imports.push(`${entry.sourceSpecifier}=${entry.sourcePath}`);
		}
		for (const target of importedPaths(walk, path)) {
			const at = out.groupOf.get(target);
			if (at != null && at != own && !below.includes(at)) below.push(at);
		}
		const globals = walk.promotedBefore.get(path);
		if (globals != null) {
			for (const target of globals) {
				const at = out.groupOf.get(target);
				if (at != null && at != own) globalKeys.push(textFingerprint(out.keys[at]));
			}
		}
		const raw = `${path}\t${textFingerprint(mod.rawSource)}\t${imports.join(",")}`;
		parts.push(globals == null ? raw : `${raw}\t${joinCsv(globals)}`);
	}
	parts.push(globalKeys.sort().join(","));
	out.below.push(below);
	return parts.join("\n");
}

export function segmentGroups(graph: ModuleGraph, baseKey: string): SegmentGroups {
	const walk = new GroupWalk(graph);
	for (const path of graph.loadOrder) {
		if (!walk.order.has(path)) visit(walk, path);
	}
	const out = new SegmentGroups();
	for (const group of walk.groups) {
		const own = out.keys.length as int32;
		for (const path of group) out.groupOf.set(path, own);
		const key = groupKey(walk, baseKey, group, out);
		out.members.push(inLoadOrder(graph, group));
		out.keys.push(key);
	}
	return out;
}

export function segmentCheckOrder(graph: ModuleGraph, groups: SegmentGroups): string[] {
	const out: string[] = [];
	for (const path of graph.loadOrder) {
		const mod = findModule(graph, path);
		if (mod != null && mod.stdPrelude) out.push(path);
	}
	for (const group of groups.members) {
		for (const path of group) {
			const mod = findModule(graph, path);
			if (mod == null || !mod.stdPrelude) out.push(path);
		}
	}
	return out;
}

const TABLES_NO_SEGMENT_CARRIES: readonly string[] = [
	"an instance hook or its mark",
	"link flags", "a well-known type",
	"C tags", "a compile-time read or a host call with no recorded input", "files read at compile time", "local generics", "forward type tables",
	"constructor variants",
];

function wellKnownShape(): int64 {
	let shape: int64 = 0;
	for (const t of wellKnownTypes()) {
		shape += t.typeFlags as uint32 as int64;
		for (const op of t.attachedOps) shape += op != null ? 1 : 0;
		shape += (t.readonlyView != null ? 3 : 0) + (t.mutableView != null ? 5 : 0) + (t.ownedType != null ? 7 : 0) + (t.plainType != null ? 11 : 0) + (t.typeInst != null ? 13 : 0);
		shape += t.typeChildren.length * 17;
	}
	return shape;
}

export function tableMarks(db: TransAmDb): string[] {
	return [
		`${hookChangeMark(db.dispatchRegistry.instantiation)}`,
		`${linkFlags().size + linkObjects().size}`, `${wellKnownShape()}`,
		`${db.exportRegistry.cTags.size}`, `${compileTimeReadCount()}/${db.routines != null ? db.routines.unrecordedCalls : 0}`, `${db.externalReads.paths.length}`, `${localGenericCount(db.dispatchRegistry.instantiation)}`, `${forwardTablesPending(db.dispatchRegistry)}`,
		`${ctorVariantRoutines(db.dispatchRegistry.ctors).length}`,
	];
}

export function movedTable(before: string[], after: string[]): string {
	for (let i = 0; i < TABLES_NO_SEGMENT_CARRIES.length; i += 1) {
		if (before[i] != after[i]) return TABLES_NO_SEGMENT_CARRIES[i];
	}
	return "";
}

const SEGMENT_MAGIC = "MSSG2";

function segmentHeader(keyText: string): string {
	return `${SEGMENT_MAGIC}\nK\t${escapeP(keyText)}\n`;
}

export class WindowRecords {
	dispatch: DispatchRecords = { classSyms: [], methodNames: [], methodSyms: [] };
	ops: KeyedOp[] = [];
	held: HeldNote[] = [];
	scans: HookScan[] = [];
	maybes: MaybeEntry[] = [];
	duVariants: Type[] = [];
	defaults: DefaultsRows = new DefaultsRows();
	flagKeys: string[] = [];
	flagTextKeys: string[] = [];
	iface: string = "";
	edges: string[] = [];
}

export class WindowOpen {
	dispatch: DispatchRecords | null = null;
	ops: int32 = 0;
	held: int32 = 0;
	scans: int32 = 0;
	maybes: int32 = 0;
	duVariants: int32 = 0;
	defaults: DefaultsMark = new DefaultsMark();
	flagKeys: int32 = 0;
	flagTextKeys: int32 = 0;
}

export function openWindow(db: TransAmDb): WindowOpen {
	if (db.generations) throw new Error("internal: a module segment records the tables of a db without generations; a check generation keeps its Maybe types and instance scans in its own hold");
	const w = new WindowOpen();
	w.dispatch = startDispatchCapture(db.dispatchRegistry);
	w.ops = opMark();
	w.held = heldNoteMark();
	w.scans = hookScanMark(db.dispatchRegistry.instantiation);
	w.maybes = maybeMark();
	w.duVariants = duVariantMark();
	w.defaults = defaultsMark(db.dispatchRegistry.defaults);
	w.flagKeys = routineFlagMark();
	w.flagTextKeys = routineFlagTextMark();
	return w;
}

export function closeWindow(db: TransAmDb, w: WindowOpen): WindowRecords {
	const records = new WindowRecords();
	records.dispatch = endDispatchCapture(db.dispatchRegistry, w.dispatch);
	records.ops = opsFrom(w.ops);
	records.held = heldNotesFrom(w.held);
	records.scans = hookScansFrom(db.dispatchRegistry.instantiation, w.scans);
	records.maybes = maybeEntriesFrom(w.maybes);
	records.duVariants = duVariantsFrom(w.duVariants);
	records.defaults = defaultsFrom(db.dispatchRegistry.defaults, w.defaults);
	records.flagKeys = routineFlagKeysFrom(w.flagKeys);
	records.flagTextKeys = routineFlagTextKeysFrom(w.flagTextKeys);
	return records;
}

export class SegmentWritten {
	refusal: string = "";
	text: string = "";
	owned: Symbol[] = [];
}

function putSegment(o: UnitOut, u: StdUnitInput, m: StdUnitModule, reg: ExtensionRegistry, exports: ModuleExports, records: WindowRecords): void {
	const dispatch = records.dispatch;
	const cache = u.base.table.identCache;
	const nameRefs: int32[] = [];
	const items: int32[] = [];
	const itemPaths: string[] = [];
	const names = o.emitting ? o.w.definedNames() : new DefinedNames();
	if (o.emitting) {
		const paths = moduleItemPaths();
		const owned = o.w.ownedSymCount();
		const noted = new HashSet<int32>();
		for (let i = -1; i < owned; i += 1) {
			const item = i < 0 ? m.ctx.itemModule : o.w.syms[i].itemModule;
			if (i >= 0) nameRefs.push(o.w.syms[i].nameId > 0 ? identRef(o, cache, o.w.syms[i].nameId) : -1);
			if (item < 0 || noted.has(item)) continue;
			if (item >= paths.length) o.fail(`item module ${item} was never numbered`);
			noted.add(item);
			items.push(item);
			itemPaths.push(item < paths.length ? paths[item] : "");
		}
	}
	const interned = o.identNames != null ? o.identNames.length : 0;
	o.begin("w");
	o.putTexts(o.identNames ?? []);
	o.end();
	o.begin("i");
	o.putIntList(nameRefs);
	o.end();
	o.begin("m");
	o.putIntList(items);
	o.putTexts(itemPaths);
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
	putExtensionMethods(o);
	const own: int32[] = [];
	for (const ext of reg.own) own.push(extRef(o, ext));
	o.begin("G");
	o.putBool(reg.base != null);
	o.putInt(reg.baseCount);
	o.putInt(reg.truncations);
	o.putIntList(own);
	o.end();
	putModuleExports(o, exports);
	putModuleRecord(o, m);
	o.begin("R");
	o.putInt(dispatch.methodSyms.length);
	for (let i = 0; i < dispatch.methodSyms.length; i += 1) {
		o.putSym(dispatch.classSyms[i]);
		o.putText(dispatch.methodNames[i]);
		o.putSym(dispatch.methodSyms[i]);
	}
	o.end();
	o.begin("O");
	o.putInt(records.ops.length);
	for (const op of records.ops) {
		o.putText(op.key);
		o.putSym(op.sym);
		o.putBool(op.canon);
	}
	o.end();
	o.begin("H");
	o.putInt(records.held.length);
	for (const note of records.held) {
		o.putType(note.slot);
		o.putType(note.held);
	}
	o.end();
	o.begin("I");
	o.putInt(records.scans.length);
	for (const scan of records.scans) {
		o.putSym(scan.owner);
		o.putType(scan.type);
	}
	o.end();
	o.begin("B");
	o.putInt(records.maybes.length);
	for (const entry of records.maybes) {
		o.putText(entry.key);
		o.putType(entry.type);
	}
	o.end();
	o.begin("V");
	o.putTypes(records.duVariants);
	o.end();
	o.begin("P");
	o.putTexts(records.flagKeys);
	o.putTexts(records.flagTextKeys);
	o.end();
	if (o.emitting) {
		const defaults = records.defaults;
		o.begin("F");
		o.putInt(defaults.checked.length);
		for (const def of defaults.checked) o.putNode(def);
		o.putInt(defaults.stored.length);
		for (let i = 0; i < defaults.stored.length; i += 1) {
			o.putNode(defaults.stored[i]);
			o.putNode(defaults.sources[i]);
		}
		o.end();
	}
	putContext(o, m.ctx, false, u);
	o.begin(".");
	o.end();
	if (o.emitting && o.identNames != null && o.identNames.length != interned) o.fail("a name was interned after the names were written");
}

export function writeModuleSegment(u: StdUnitInput, m: StdUnitModule, records: WindowRecords, emit: boolean = true): SegmentWritten {
	const out = new SegmentWritten();
	const reg = m.ctx.extensionRegistry;
	const at = u.db.exportRegistry.moduleIndex.get(m.path);
	if (at == null) out.refusal = `${m.path} registered no exports`;
	else if (m.ctx.preludeInterf.size != 0) out.refusal = `${m.path} holds a prelude interface of its own`;
	else if (reg == null || reg.sealed || reg.exportLayer != null || reg.sourceSeen != 0) out.refusal = `${m.path} holds an extension registry other modules read`;
	if (at == null || reg == null || out.refusal != "") return out;
	const exports = u.db.exportRegistry.entries[at];
	const o = new UnitOut();
	o.w.ownPath = m.path;
	o.identNames = [];
	o.ctxs = [u.base, m.ctx];
	o.ctxIdx.set(u.base, 0);
	o.ctxIdx.set(m.ctx, 1);
	o.regs = [reg];
	o.regIdx.set(reg, 0);
	for (const ext of reg.own) addExt(o, ext);
	for (const info of exports.symbols) {
		addExt(o, info.ext);
		for (const ext of info.overloadExts) addExt(o, ext);
	}
	try {
		putSegment(o, u, m, reg, exports, records);
		o.w.closeOver();
		const defaults = records.defaults;
		for (const def of defaults.checked) {
			if (o.w.idxNode(def) < 0) o.fail("a default its check noted is not in the module's rows");
		}
		for (const stored of defaults.stored) {
			if (o.w.idxNode(stored) < 0) o.fail("a default its check noted is not in the module's rows");
		}
		for (const source of defaults.sources) o.w.enqNode(source);
		o.w.closeOver();
		if (emit) {
			o.emitting = true;
			o.lines = [SEGMENT_MAGIC, `K\t${escapeP(u.keyText)}`];
			o.begin("E");
			o.putText(records.iface);
			o.putTexts(records.edges);
			o.end();
			o.w.emitObjectRows(o.lines);
			putSegment(o, u, m, reg, exports, records);
		}
	} catch (e) {
		o.fail(`the writer threw: ${(e as Error).message}`);
	}
	for (const t of o.w.types) {
		if (o.problem == "" && hookMayMark(u.db.dispatchRegistry.instantiation, t)) o.fail("an instance a later hook could mark");
	}
	out.refusal = o.problem;
	if (o.problem != "") return out;
	out.text = emit ? o.lines.join("\n") : "";
	const owned = o.w.ownedSymCount();
	for (let i = 0; i < owned; i += 1) out.owned.push(o.w.syms[i]);
	return out;
}

export class SegmentIn {
	u: UnitIn;
	names: DefinedNames = new DefinedNames();
	items: HashMap<int32, int32> = new HashMap<int32, int32>();
	iface: string = "";
	edges: string[] = [];

	constructor(body: string) {
		this.u = new UnitIn(body);
	}
}

export class SegmentRead {
	module: StdUnitModule;
	exports: ModuleExports;
	records: WindowRecords;

	constructor(module: StdUnitModule, exports: ModuleExports, records: WindowRecords) {
		this.module = module;
		this.exports = exports;
		this.records = records;
	}
}

function itemAt(seg: SegmentIn, written: int32): int32 {
	if (written < 0) return written;
	const here = seg.items.get(written);
	if (here == null) {
		seg.u.miss(`item module ${written} has no path in the segment`);
		return -1;
	}
	return here;
}

function readNames(seg: SegmentIn, base: CheckerContext, homes: HomeTable): void {
	const u = seg.u;
	let tag = u.rd.startRow();
	while (tag >= 0 && u.objs.readObjectRow(tag, u.rd)) {
		if (u.rd.bad) {
			u.miss("a malformed object row");
			return;
		}
		tag = u.rd.startRow();
	}
	u.peeked = tag;
	const syms = u.objs.syms;
	if (u.row("w")) {
		const idents: int32[] = [];
		for (const name of u.getTexts()) idents.push(getIdentId(base.table.identCache, name));
		u.idents = idents;
		u.close();
	}
	if (u.row("i")) {
		const refs = u.getIntList();
		if (refs.length != syms.length) u.miss("name ids do not cover every symbol row");
		for (let i = 0; i < refs.length && i < syms.length; i += 1) syms[i].nameId = refs[i] < 0 ? 0 : identAt(u, refs[i]);
		u.close();
	}
	if (u.row("m")) {
		const items = u.getIntList();
		const paths = u.getTexts();
		if (items.length != paths.length) u.miss("item modules and their paths differ in count");
		for (let i = 0; i < items.length && i < paths.length; i += 1) seg.items.set(items[i], moduleItemId(paths[i]));
		for (const s of syms) s.itemModule = itemAt(seg, s.itemModule);
		u.close();
	}
	if (u.row("d")) {
		const n = u.getCount();
		u.close();
		for (let i = 0; i < n && u.problem == ""; i += 1) {
			if (!u.row("D")) return;
			seg.names.keys.push(u.getText());
			seg.names.syms.push(u.getI32());
			seg.names.ownTypes.push(u.getI32());
			seg.names.nominalTypes.push(u.getI32());
			u.close();
		}
	}
	if (u.problem != "") return;
	const held = homes.homeDefined(seg.names, syms, u.objs.types);
	if (held != "") u.miss(`the name ${held} is defined twice or outside the segment's rows`);
}

export function segmentInputs(body: string, keyText: string): SegmentIn {
	const seg = new SegmentIn(body);
	const header = segmentHeader(keyText);
	if (!body.startsWith(header)) {
		seg.u.miss("a foreign or mismatched segment");
		return seg;
	}
	seg.u.rd.pos = header.byteLength as int32;
	try {
		if (seg.u.row("E")) {
			seg.iface = seg.u.getText();
			seg.edges = seg.u.getTexts();
			seg.u.close();
		}
	} catch (e) {
		seg.u.miss(`the reader threw: ${(e as Error).message}`);
	}
	return seg;
}

export function openSegmentRows(seg: SegmentIn, base: CheckerContext, homes: HomeTable): void {
	seg.u.objs.homes = homes;
	try {
		readNames(seg, base, homes);
	} catch (e) {
		seg.u.miss(`the reader threw: ${(e as Error).message}`);
	}
}

export function openSegment(body: string, keyText: string, base: CheckerContext, homes: HomeTable): SegmentIn {
	const seg = segmentInputs(body, keyText);
	if (seg.u.problem == "") openSegmentRows(seg, base, homes);
	return seg;
}

export function dropSegment(seg: SegmentIn, homes: HomeTable): void {
	homes.forgetDefined(seg.names, seg.u.objs.syms, seg.u.objs.types);
}

function readLinked(seg: SegmentIn, db: TransAmDb, graph: ModuleGraph, base: CheckerContext): SegmentRead | null {
	const u = seg.u;
	const pos = u.rd.pos;
	const last = u.rd.last;
	if (!u.objs.linkTypesAndSymbols() || !u.objs.linkNodes(u.rd)) {
		u.miss(u.objs.missing != "" ? `the name ${u.objs.missing} has no home` : "the object rows do not link");
		return null;
	}
	u.rd.pos = pos;
	u.rd.last = last;
	readExtensionMethods(u);
	const reg = importedExtensionRegistry(base, null);
	if (u.row("G")) {
		const layered = u.getBool();
		const baseCount = u.getI32();
		reg.truncations = u.getI32();
		const own = u.getIntList();
		u.close();
		if (layered != (reg.base != null) || baseCount != reg.baseCount) u.miss("the shared extension layer is not the one the segment was checked against");
		for (const k of own) {
			const ext = extAt(u, k);
			if (ext != null) registerExtension(reg, ext);
		}
		if (reg.own.length != own.length) u.miss("an extension of the segment did not register");
	}
	u.regs.push(reg);
	const exports = readModuleExports(u);
	const m = u.problem == "" ? readModuleRecord(u) : null;
	const records = new WindowRecords();
	records.iface = seg.iface;
	records.edges = seg.edges;
	const dispatch = records.dispatch;
	if (u.problem == "" && u.row("R")) {
		const n = u.getCount();
		for (let i = 0; i < n && u.problem == ""; i += 1) {
			const classSym = u.getSym();
			const methodName = u.getText();
			const methodSym = u.getSym();
			if (classSym == null || methodSym == null) {
				u.miss(`a dispatch record of '${methodName}' names no symbol`);
				break;
			}
			dispatch.classSyms.push(classSym);
			dispatch.methodNames.push(methodName);
			dispatch.methodSyms.push(methodSym);
		}
		u.close();
	}
	if (u.problem == "" && u.row("O")) {
		const n = u.getCount();
		for (let i = 0; i < n && u.problem == ""; i += 1) {
			const key = u.getText();
			const sym = u.getSym();
			const canon = u.getBool();
			if (sym == null) u.miss(`the type-bound op ${key} names no symbol`);
			else if (opByKey(key) != null) u.miss("a type-bound op of the segment is already lifted");
			else records.ops.push({ key, sym, canon });
		}
		u.close();
	}
	if (u.problem == "" && u.row("H")) {
		const n = u.getCount();
		for (let i = 0; i < n && u.problem == ""; i += 1) {
			const slot = u.getType();
			const held = u.getType();
			if (slot == null || held == null) u.miss("a held-slot note names no type");
			else records.held.push({ slot, held });
		}
		u.close();
	}
	if (u.problem == "" && u.row("I")) {
		const n = u.getCount();
		for (let i = 0; i < n && u.problem == ""; i += 1) {
			const owner = u.getSym();
			const type = u.getType();
			if (owner == null || type == null) u.miss("an instance scan names no owner or type");
			else records.scans.push({ owner, type, generations: [] });
		}
		u.close();
	}
	if (u.problem == "" && u.row("B")) {
		const n = u.getCount();
		for (let i = 0; i < n && u.problem == ""; i += 1) {
			const key = u.getText();
			const type = u.getType();
			if (type == null) u.miss(`the Maybe type ${key} names no type`);
			else records.maybes.push({ key, type });
		}
		u.close();
	}
	if (u.problem == "" && u.row("V")) {
		for (const v of u.getTypes()) {
			if (v == null) u.miss("a union variant of the segment names no type");
			else records.duVariants.push(v);
		}
		u.close();
	}
	if (u.problem == "" && u.row("P")) {
		records.flagKeys = u.getTexts();
		records.flagTextKeys = u.getTexts();
		u.close();
	}
	if (u.problem == "" && u.row("F")) {
		const defaults = records.defaults;
		const checked = u.getCount();
		for (let i = 0; i < checked && u.problem == ""; i += 1) {
			const def = u.getNode();
			if (def == null) u.miss("a default of the segment names no node");
			else defaults.checked.push(def);
		}
		const stored = u.getCount();
		for (let i = 0; i < stored && u.problem == ""; i += 1) {
			const at = u.getNode();
			const source = u.getNode();
			if (at == null || source == null) u.miss("a default of the segment names no node");
			else {
				defaults.stored.push(at);
				defaults.sources.push(source);
			}
		}
		u.close();
	}
	if (u.problem != "" || exports == null || m == null) return null;
	const mod = findModule(graph, m.path);
	if (mod == null || exports.modulePath != m.path) {
		u.miss(`${m.path} is not the module this graph restores`);
		return null;
	}
	const cache = base.table.identCache;
	const ctx = createContextWithCache(cache, db.dispatchRegistry);
	ctx.moduleGraph = graph;
	ctx.currentModule = mod;
	ctx.exportRegistry = db.exportRegistry;
	ctx.cancelCtx = db.cancelCtx;
	ctx.routines = db.routines;
	ctx.preludeCtx = base;
	ctx.compilerFuncs = base.compilerFuncs;
	ctx.targetInfo = base.targetInfo;
	ctx.outOfTree = u.objs.nodes;
	u.ctxs.push(base);
	u.ctxs.push(ctx);
	readContext(u, ctx, cache);
	ctx.itemModule = itemAt(seg, ctx.itemModule);
	if (ctx.modulePath != m.path) u.miss(`the context restored for ${m.path} checked ${ctx.modulePath}`);
	if (u.row(".")) u.close();
	if (u.rd.startRow() >= 0) u.miss("rows follow the end of the segment");
	if (u.problem != "") return null;
	m.ctx = ctx;
	return new SegmentRead(m, exports, records);
}

export function finishSegment(seg: SegmentIn, db: TransAmDb, graph: ModuleGraph, base: CheckerContext): SegmentRead | null {
	if (seg.u.problem != "") return null;
	try {
		return readLinked(seg, db, graph, base);
	} catch (e) {
		seg.u.miss(`the reader threw: ${(e as Error).message}`);
		return null;
	}
}

export function restoreSegment(read: SegmentRead, db: TransAmDb): void {
	const m = read.module;
	updateModuleExports(db.exportRegistry, m.path, read.exports.symbols);
	const dispatch = read.records.dispatch;
	for (let i = 0; i < dispatch.methodSyms.length; i += 1) {
		dispatchRecordMethod(db.dispatchRegistry, dispatch.classSyms[i], dispatch.methodNames[i], dispatch.methodSyms[i]);
	}
	replayOps(read.records.ops);
	replayHeldNotes(read.records.held);
	replayHookScans(db.dispatchRegistry.instantiation, read.records.scans);
	replayMaybeEntries(read.records.maybes);
	replayDuVariants(read.records.duVariants);
	replayDefaults(db.dispatchRegistry.defaults, read.records.defaults);
	prewarmRoutineFlags(read.records.flagKeys);
	prewarmRoutineFlagTexts(read.records.flagTextKeys);
	dbRestoreCheck(db, m.path, m.ctx, m.program, m.record);
	for (const sym of immutableModuleConsts({ path: m.path, program: m.program, ctx: m.ctx })) forgetImmutableModuleConst(sym);
}

export function segmentsRequested(): boolean {
	return env.get("MSC_SEGMENTS") == "1";
}

function segmentPath(keyText: string, path: string): string {
	const root = globalCacheRoot();
	return root == "" ? "" : `${root}/segments/${SEGMENT_MAGIC}/${hashContent(keyText)}-${hashContent(path)}.seg`;
}

const FATE_UNDECIDED: int32 = 0;
const FATE_RESTORED: int32 = 1;
const FATE_CHECKED: int32 = 2;

class SegmentTurn {
	path: string = "";
	group: int32 = -1;
	held: boolean = false;
	marks: string[] = [];
	contexts: int32 = 0;
	collected: int32 = 0;
	bound: HashSet<string> = new HashSet<string>();
	window: WindowOpen = new WindowOpen();
	outerCtors: CtorRow[] | null = null;
}

export class GraphSegments {
	db: TransAmDb;
	graph: ModuleGraph;
	base: CheckerContext;
	groups: SegmentGroups;
	off: string = "the std unit holds no symbols yet";
	homes: HomeTable | null = null;
	baseSyms: HashSet<Symbol> = new HashSet<Symbol>();
	owners: HashMap<Symbol, int32> = new HashMap<Symbol, int32>();
	fate: int32[] = [];
	homedChecked: HashSet<int32> = new HashSet<int32>();
	turnsLeft: int32[] = [];
	reads: HashMap<string, SegmentRead> = new HashMap<string, SegmentRead>();
	refusals: HashMap<int32, string> = new HashMap<int32, string>();
	unhomeable: HashSet<int32> = new HashSet<int32>();
	checked: HashMap<string, CheckerContext> = new HashMap<string, CheckerContext>();
	records: HashMap<string, WindowRecords> = new HashMap<string, WindowRecords>();
	ctors: HashMap<string, CtorRow[]> = new HashMap<string, CtorRow[]>();
	earlyBinder: HashMap<string, string> = new HashMap<string, string>();
	collectedBy: HashMap<string, string> = new HashMap<string, string>();
	ifaces: HashMap<string, string> = new HashMap<string, string>();
	texts: HashMap<string, string> = new HashMap<string, string>();
	turn: SegmentTurn | null = null;
	restored: int32 = 0;
	written: int32 = 0;
	kept: int32 = 0;
	ifaceMs: float64 = 0;
	reasons: Map<string, int32> = new Map<string, int32>();
	readMs: float64 = 0;
	writeMs: float64 = 0;

	constructor(db: TransAmDb, graph: ModuleGraph, base: CheckerContext, baseKey: string) {
		this.db = db;
		this.graph = graph;
		this.base = base;
		this.groups = segmentGroups(graph, baseKey);
		for (const members of this.groups.members) {
			let user = 0;
			let prelude = 0;
			for (const path of members) {
				const mod = findModule(graph, path);
				if (mod == null || (mod.source == "" && mod.program == null)) continue;
				if (mod.stdPrelude) prelude += 1;
				else user += 1;
			}
			this.fate.push(user == 0 ? FATE_RESTORED : prelude == 0 ? FATE_UNDECIDED : FATE_CHECKED);
			this.turnsLeft.push(user as int32);
		}
	}
}

function note(this s: GraphSegments, why: string): void {
	s.reasons.set(why, (s.reasons.get(why) ?? 0) + 1);
}

function refuseWriting(this s: GraphSegments, group: int32, why: string): void {
	if (s.refusals.has(group)) return;
	s.refusals.set(group, why);
	s.note(why);
}

function refuse(this s: GraphSegments, group: int32, why: string): void {
	s.unhomeable.add(group);
	s.refuseWriting(group, why);
}

function userMembers(this s: GraphSegments, group: int32): string[] {
	const out: string[] = [];
	for (const path of s.groups.members[group]) {
		const mod = findModule(s.graph, path);
		if (mod != null && !mod.stdPrelude && (mod.source != "" || mod.program != null)) out.push(path);
	}
	return out;
}

export function homeLoadedBase(this s: GraphSegments, base: CheckerContext, unitSymbols: Symbol[]): void {
	const started = performance.now();
	s.base = base;
	const homes = new HomeTable();
	const twice = homes.homeSymbols(unitSymbols);
	if (twice != "") {
		s.off = `the std unit defines ${twice} twice`;
		return;
	}
	for (const sym of unitSymbols) s.baseSyms.add(sym);
	s.homes = homes;
	s.off = "";
	s.readMs += performance.now() - started;
}

export function ownWrittenBase(this s: GraphSegments, base: CheckerContext, unitSymbols: Symbol[]): void {
	s.base = base;
	if (unitSymbols.length == 0) {
		s.off = "the std unit was not written";
		return;
	}
	for (const sym of unitSymbols) s.baseSyms.add(sym);
	s.off = "";
}

function inputFingerprint(this s: GraphSegments, kind: TaQueryKind, path: string): string | null {
	if (kind == TaQueryKind.TypeCheck) {
		const iface = s.ifaces.get(path);
		if (iface != null) return iface;
		const mod = findModule(s.graph, path);
		if (mod == null || !mod.stdPrelude) return null;
	} else if (kind != TaQueryKind.FileText && kind != TaQueryKind.Parse && kind != TaQueryKind.Preprocess) {
		return null;
	}
	const known = s.texts.get(path);
	if (known != null) return known;
	const text = dbFileTextOf(s.db, path);
	const fingerprint = text == null ? "absent" : textFingerprint(text);
	s.texts.set(path, fingerprint);
	return fingerprint;
}

function inputsMoved(this s: GraphSegments, group: int32, edges: string[]): string {
	if (edges.length % 3 != 0) return "a segment's inputs are malformed";
	for (let i = 0; i < edges.length; i += 3) {
		const kind = parseInt(edges[i]) as TaQueryKind;
		const target = edges[i + 1];
		if (s.groups.groupOf.get(target) == group) continue;
		const now = s.inputFingerprint(kind, target);
		if (now == null) return "an input this check read has no fingerprint in this build";
		if (now == edges[i + 2]) continue;
		if (kind == TaQueryKind.TypeCheck) return "an import's interface changed";
		if (kind == TaQueryKind.Impl) return "a body this check read changed";
		return "an input this check read changed";
	}
	return "";
}

function restoreGroup(this s: GraphSegments, group: int32, homes: HomeTable): string {
	const key = s.groups.keys[group];
	const paths = s.userMembers(group);
	const opened: SegmentIn[] = [];
	const reads: SegmentRead[] = [];
	let why = "";
	for (const path of paths) {
		const stored = try readFile(segmentPath(key, path)) catch "";
		if (stored == "") {
			why = "no segment";
			break;
		}
		const body = checkedRowPayload(stored);
		if (body == null) {
			why = "the segment payload checksum does not match";
			break;
		}
		const seg = segmentInputs(body, key);
		why = seg.u.problem;
		if (why == "") why = s.inputsMoved(group, seg.edges);
		if (why != "") break;
		openSegmentRows(seg, s.base, homes);
		opened.push(seg);
		why = seg.u.problem;
		if (why != "") break;
	}
	for (let i = 0; i < opened.length && why == ""; i += 1) {
		const read = finishSegment(opened[i], s.db, s.graph, s.base);
		if (read == null) why = opened[i].u.problem;
		else if (read.module.path != paths[i]) why = "a segment holds another module";
		else if (dbCheckRecordMissing(s.db, read.module.record) != "") why = "a segment depends on a file this build does not hold";
		else reads.push(read);
	}
	if (why != "") {
		for (const seg of opened) dropSegment(seg, homes);
		return why;
	}
	for (let i = 0; i < reads.length; i += 1) {
		restoreSegment(reads[i], s.db);
		noteEffectsChecked(s.db.dispatchRegistry, paths[i]);
		s.reads.set(paths[i], reads[i]);
		s.ifaces.set(paths[i], reads[i].records.iface);
		const objs = opened[i].u.objs;
		for (let k = 0; k < objs.symTypeIdx.length; k += 1) s.owners.set(objs.syms[k], group);
		markUsed(segmentPath(key, paths[i]), nowSeconds());
	}
	s.restored += reads.length;
	return "";
}

function importsReady(this s: GraphSegments, group: int32): boolean {
	for (const below of s.groups.below[group]) {
		if (s.fate[below] != FATE_RESTORED && !s.homedChecked.has(below)) return false;
	}
	return true;
}

function decide(this s: GraphSegments, group: int32): void {
	s.fate[group] = FATE_CHECKED;
	for (const below of s.groups.below[group]) {
		if (s.fate[below] == FATE_UNDECIDED) s.decide(below);
	}
	const homes = s.homes;
	if (homes == null) return;
	if (!s.importsReady(group)) {
		s.note("miss: an import is checked again");
		return;
	}
	const started = performance.now();
	const why = s.restoreGroup(group, homes);
	s.readMs += performance.now() - started;
	if (why == "") s.fate[group] = FATE_RESTORED;
	else s.note(`miss: ${why}`);
}

export function beginTurn(this s: GraphSegments, path: string): void {
	s.turn = null;
	const group = s.groups.groupOf.get(path);
	if (group == null || s.off != "") return;
	if (s.fate[group] == FATE_UNDECIDED) s.decide(group);
	if (s.fate[group] == FATE_RESTORED) return;
	const turn = new SegmentTurn();
	turn.path = path;
	turn.group = group;
	turn.held = dbHoldsCheck(s.db, path);
	if (turn.held) s.refuse(group, "a module was checked before its turn");
	if (s.db.bound.has(path)) {
		const binder = s.earlyBinder.get(path);
		const by = binder != null ? s.groups.groupOf.get(binder) : null;
		if (by == null || by != group) s.refuse(group, "a module was bound by a check outside its import cycle");
	}
	turn.marks = tableMarks(s.db);
	turn.contexts = s.db.contexts.size as int32;
	turn.collected = s.db.cache.collected;
	for (const bound of s.db.bound.keys()) turn.bound.add(bound);
	turn.window = openWindow(s.db);
	turn.outerCtors = startCtorCapture(s.db.dispatchRegistry.ctors);
	s.turn = turn;
}

export function endTurn(this s: GraphSegments, path: string, ctx: CheckerContext | null): void {
	const turn = s.turn;
	s.turn = null;
	if (turn == null || turn.path != path) return;
	s.records.set(path, closeWindow(s.db, turn.window));
	s.ctors.set(path, endCtorCapture(s.db.dispatchRegistry.ctors, turn.outerCtors));
	for (const bound of s.db.bound.keys()) {
		if (turn.bound.has(bound)) continue;
		if (!s.earlyBinder.has(bound)) s.earlyBinder.set(bound, path);
		if (s.groups.groupOf.get(bound) != turn.group) s.refuse(turn.group, "a check bound a module outside its import cycle");
	}
	if (s.db.cache.collected != turn.collected) {
		for (const other of s.graph.loadOrder) {
			const mod = findModule(s.graph, other);
			if (mod == null || mod.stdPrelude || s.reads.has(other) || s.collectedBy.has(other) || !dbExportsCollected(s.db, other)) continue;
			s.collectedBy.set(other, path);
			if (s.groups.groupOf.get(other) != turn.group) s.refuse(turn.group, "a check collected the exports of a module outside its import cycle");
		}
	}
	if (ctx == null) {
		s.refuse(turn.group, "a module produced no check");
		return;
	}
	s.checked.set(path, ctx);
	const started = performance.now();
	s.ifaces.set(path, textFingerprint(ifaceDigest(ctx)));
	const spent = performance.now() - started;
	s.ifaceMs += spent;
	flowAddMs("segments.iface", spent);
	const moved = movedTable(turn.marks, tableMarks(s.db));
	if (moved != "") s.refuseWriting(turn.group, `a check moved ${moved}`);
	if ((s.db.contexts.size as int32) - turn.contexts != (turn.held ? 0 : 1)) s.refuse(turn.group, "another module was checked inside a module's check");
}

function sameTexts(a: string[], b: string[]): boolean {
	if (a.length != b.length) return false;
	for (let i = 0; i < a.length; i += 1) {
		if (a[i] != b[i]) return false;
	}
	return true;
}

function holdsSegment(this s: GraphSegments, keyText: string, path: string, records: WindowRecords): boolean {
	const stored = try readFile(segmentPath(keyText, path)) catch "";
	if (stored == "") return false;
	const body = checkedRowPayload(stored);
	if (body == null) return false;
	const seg = segmentInputs(body, keyText);
	return seg.u.problem == "" && seg.iface == records.iface && sameTexts(seg.edges, records.edges);
}

function writeGroup(this s: GraphSegments, group: int32, paths: string[], publish: boolean): string {
	const groupOpsByOwner = new HashMap<string, KeyedOp[]>();
	for (const path of paths) groupOpsByOwner.set(path, []);
	for (const path of paths) {
		const records = s.records.get(path);
		if (records == null) return "a module has no current check";
		for (const op of records.ops) {
			const owner = op.canon && groupOpsByOwner.has(op.sym.modulePath) ? op.sym.modulePath : path;
			groupOpsByOwner.get(owner)!.push(op);
		}
	}
	const u = new StdUnitInput(s.db, s.graph, s.base);
	u.keyText = s.groups.keys[group];
	const owned: Symbol[] = [];
	const lifted = new HashSet<Symbol>();
	const texts: string[] = [];
	const kept: boolean[] = [];
	for (const path of paths) {
		const mod = findModule(s.graph, path);
		const ctx = s.checked.get(path);
		const program = lookupModuleProgram(s.db.dispatchRegistry.instantiation, path);
		const record = dbCheckRecord(s.db, path);
		const records = s.records.get(path);
		if (mod == null || ctx == null || program == null || record == null || records == null || lookupModuleCtx(s.db.dispatchRegistry.instantiation, path) != ctx) return "a module has no current check";
		if (mod.extraPrelude) return "a build.ms global import";
		const collector = record.collected ? s.collectedBy.get(path) : path;
		if (collector == null || s.groups.groupOf.get(collector) != group) return "a module's exports were collected by a check outside its import cycle";
		if (errorCount(ctx) != 0) return "a module reports an error";
		const m = new StdUnitModule();
		m.path = path;
		m.ctx = ctx;
		m.program = program;
		m.exportNames = mod.exportNames;
		m.record = record;
		records.ops = groupOpsByOwner.get(path)!;
		let keep = false;
		if (publish) {
			const iface = s.ifaces.get(path);
			if (iface == null) return "a module has no interface fingerprint";
			records.iface = iface;
			records.edges = [];
			for (let i = 0; i < record.kinds.length; i += 1) {
				if (s.groups.groupOf.get(record.paths[i]) == group) continue;
				const fingerprint = s.inputFingerprint(record.kinds[i], record.paths[i]);
				if (fingerprint == null) return `an input a check read has no fingerprint (kind ${record.kinds[i] as int32})`;
				records.edges.push(`${record.kinds[i] as int32}`);
				records.edges.push(record.paths[i]);
				records.edges.push(fingerprint);
			}
			keep = s.holdsSegment(u.keyText, path, records);
		}
		kept.push(keep);
		const out = writeModuleSegment(u, m, records, publish && !keep);
		if (out.refusal != "") return out.refusal.split(path).join("<module>");
		for (const op of records.ops) lifted.add(op.sym);
		texts.push(out.text);
		for (const sym of out.owned) owned.push(sym);
	}
	const ownedHere = new HashSet<Symbol>();
	for (const sym of owned) {
		if (s.baseSyms.has(sym)) return "a symbol row the std unit owns";
		const other = s.owners.get(sym);
		if (other != null && other != group) return "a symbol row an earlier segment owns";
		if (isTypeBoundOp(sym) && !lifted.has(sym)) return "a type-bound op another check lifted";
		ownedHere.add(sym);
	}
	for (const path of paths) {
		for (const row of s.ctors.get(path) ?? []) {
			if (!ownedHere.has(row.owner)) return "a check gave a constructor routine to a symbol outside its segments";
		}
	}
	for (const sym of owned) s.owners.set(sym, group);
	for (let i = 0; publish && i < paths.length; i += 1) {
		const file = segmentPath(u.keyText, paths[i]);
		if (kept[i]) {
			markUsed(file, nowSeconds());
			s.kept += 1;
		} else if (publishRows(file, texts[i])) {
			s.written += 1;
		} else {
			return "a segment could not be published";
		}
	}
	const homes = s.homes;
	if (homes != null) {
		const twice = homes.homeSymbols(owned);
		if (twice != "") {
			s.off = `a checked group defines ${twice} twice`;
			return s.off;
		}
		s.homedChecked.add(group);
	}
	return "";
}

export function finishTurn(this s: GraphSegments, path: string, exportNames: string[]): void {
	const group = s.groups.groupOf.get(path);
	if (group == null || s.off != "") return;
	const read = s.reads.get(path);
	if (read != null && read.module.exportNames.join("\n") != exportNames.join("\n")) {
		throw new Error(`internal: the segment restored ${path} with exports [${exportNames.join(", ")}], its check collected [${read.module.exportNames.join(", ")}]`);
	}
	s.turnsLeft[group] -= 1;
	if (s.turnsLeft[group] != 0 || s.fate[group] != FATE_CHECKED || s.unhomeable.has(group)) return;
	const started = performance.now();
	const why = s.writeGroup(group, s.userMembers(group), !s.refusals.has(group));
	if (why != "") s.refuse(group, why);
	s.writeMs += performance.now() - started;
}

export function segmentsReport(this s: GraphSegments): string {
	let reasons = s.off != "" ? ` [${s.off}]` : "";
	for (const [why, count] of s.reasons) reasons = `${reasons} [${why}]x${count}`;
	return `restored=${s.restored} written=${s.written} kept=${s.kept} iface=${s.ifaceMs}ms read=${s.readMs}ms write=${s.writeMs}ms${reasons}`;
}

function chainWithCycle(top: string, cycleSide: string): ModuleGraph {
	const entries: MapEntry[] = [
		{ entryPath: "/p/a.ms", entrySource: `import { b } from "./b"; ${top}` },
		{
			entryPath: "/p/b.ms",
			entrySource: 'import { c } from "./c"; export const b = 1;',
		},
		{
			entryPath: "/p/c.ms",
			entrySource: `import { b } from "./b"; ${cycleSide}`,
		},
	];
	return loadModuleGraph("/p/a.ms", createMapProvider(entries));
}

function keyOf(groups: SegmentGroups, path: string): string {
	return groups.keys[groups.groupOf.get(path)!];
}

test "an import cycle is one group, placed before the group that imports it" {
	const groups = segmentGroups(
		chainWithCycle("export const a = b;", "export const c = 2;"),
		"base",
	);
	assert groups.members.length == 2;
	assert groups.members[0].length == 2 && groups.members[1].length == 1;
	assert groups.groupOf.get("/p/b.ms") == 0 && groups.groupOf.get("/p/c.ms") == 0;
	assert groups.members[1][0] == "/p/a.ms";
}

test "a group's key follows its members and their import lists, not the text of what they import or of their importers" {
	const first = segmentGroups(
		chainWithCycle("export const a = b;", "export const c = 2;"),
		"base",
	);
	const importerEdited = segmentGroups(
		chainWithCycle("export const a = b + 1;", "export const c = 2;"),
		"base",
	);
	assert keyOf(importerEdited, "/p/b.ms") == keyOf(first, "/p/b.ms");
	assert keyOf(importerEdited, "/p/a.ms") != keyOf(first, "/p/a.ms");
	const cycleEdited = segmentGroups(
		chainWithCycle("export const a = b;", "export const c = 3;"),
		"base",
	);
	assert keyOf(cycleEdited, "/p/b.ms") != keyOf(first, "/p/b.ms");
	assert keyOf(cycleEdited, "/p/a.ms") == keyOf(first, "/p/a.ms");
	assert keyOf(first, "/p/b.ms") == keyOf(first, "/p/c.ms");
}

test "another base key gives every group another key" {
	const graph = chainWithCycle("export const a = b;", "export const c = 2;");
	const one = segmentGroups(graph, "base");
	const other = segmentGroups(graph, "other base");
	assert keyOf(one, "/p/a.ms") != keyOf(other, "/p/a.ms");
	assert keyOf(one, "/p/b.ms") != keyOf(other, "/p/b.ms");
}

function cycleWithLateImport(nested: boolean): ModuleGraph {
	return loadModuleGraph("/p/main.ms", createMapProvider([
		{ entryPath: "/p/main.ms", entrySource: 'import { a } from "./a";' },
		{
			entryPath: "/p/a.ms",
			entrySource: 'import { b } from "./b"; import { d } from "./d"; export const a = 1;',
		},
		{ entryPath: "/p/b.ms", entrySource: 'import { a } from "./a"; export const b = 2;' },
		{
			entryPath: "/p/d.ms",
			entrySource: nested ? 'import { e } from "./e"; export const d = 3;' : "export const d = 3;",
		},
		{ entryPath: "/p/e.ms", entrySource: "export const e = 4;" },
	]));
}

test "a segment group checks its outside import before its first member" {
	const graph = cycleWithLateImport(false);
	const original = graph.loadOrder.join(",");
	assert original == "/p/b.ms,/p/d.ms,/p/a.ms,/p/main.ms";
	const order = segmentCheckOrder(graph, segmentGroups(graph, "base"));
	assert order.join(",") == "/p/d.ms,/p/b.ms,/p/a.ms,/p/main.ms";
	assert graph.loadOrder.join(",") == original;
}

test "a segment group's outside import follows its own imports" {
	const graph = cycleWithLateImport(true);
	const order = segmentCheckOrder(graph, segmentGroups(graph, "base"));
	assert order.join(",") == "/p/e.ms,/p/d.ms,/p/b.ms,/p/a.ms,/p/main.ms";
}

test "segment checking leaves the prelude prefix in its original order" {
	const graph = cycleWithLateImport(true);
	findModule(graph, "/p/b.ms")!.stdPrelude = true;
	findModule(graph, "/p/e.ms")!.stdPrelude = true;
	const order = segmentCheckOrder(graph, segmentGroups(graph, "base"));
	assert order.join(",") == "/p/b.ms,/p/e.ms,/p/d.ms,/p/a.ms,/p/main.ms";
}

const LIB_SOURCE = "export class Box {\n\tv: int32 = 0;\n\tget(): int32 { return this.v; }\n}\nexport function two(): int32 { return 2; }";
const APP_SOURCE = 'import { Box, two } from "./lib";\nexport function four(b: Box): int32 { return two() + two() + b.get(); }';

class CheckedPair {
	graph: ModuleGraph;
	db: TransAmDb;
	base: CheckerContext;
	records: HashMap<string, WindowRecords> = new HashMap<string, WindowRecords>();
	moved: string = "";

	constructor(lib: string = LIB_SOURCE, app: string = APP_SOURCE) {
		const entries: MapEntry[] = [
			{ entryPath: "/s/lib.ms", entrySource: lib },
			{ entryPath: "/s/app.ms", entrySource: app },
		];
		this.graph = loadModuleGraph("/s/app.ms", createMapProvider(entries));
		this.db = createTransAmDb();
		this.db.generations = false;
		this.graph.dispatchRegistry = this.db.dispatchRegistry;
		this.base = preludeContextFor(this.db.stdPath, ".cms", this.db.resolverConfig.defines, this.db.dispatchRegistry);
		this.db.preludeCtx = this.base;
		dbBindGraph(this.db, this.graph);
	}
}

function checkOf(p: CheckedPair, path: string): CheckerContext {
	const before = tableMarks(p.db);
	const window = openWindow(p.db);
	const ctx = dbTypeCheck(p.db, path);
	p.records.set(path, closeWindow(p.db, window));
	if (p.moved == "") p.moved = movedTable(before, tableMarks(p.db));
	if (ctx == null || errorCount(ctx) != 0) throw new Error(`${path} did not check clean`);
	return ctx;
}

function checkedModule(p: CheckedPair, path: string, ctx: CheckerContext): StdUnitModule {
	const m = new StdUnitModule();
	m.path = path;
	m.ctx = ctx;
	m.program = ctx.topProgram!;
	m.record = dbCheckRecord(p.db, path)!;
	return m;
}

function segmentOf(p: CheckedPair, m: StdUnitModule, records: WindowRecords): string {
	const path = m.path;
	const u = new StdUnitInput(p.db, p.graph, p.base);
	u.keyText = "pair";
	const written = writeModuleSegment(u, m, records);
	if (written.refusal != "") throw new Error(`${path} wrote no segment: ${written.refusal}`);
	return written.text;
}

function baseHomes(p: CheckedPair): HomeTable {
	const o = new UnitOut();
	o.ctxs = [p.base];
	o.ctxIdx.set(p.base, 0);
	putContext(o, p.base, true, new StdUnitInput(p.db, p.graph, p.base));
	o.w.closeOver();
	const homes = new HomeTable();
	const twice = homes.homeSymbols(o.w.syms);
	if (twice != "") throw new Error(`the prelude defines ${twice} twice`);
	return homes;
}

function restored(p: CheckedPair, homes: HomeTable, text: string): SegmentRead {
	const seg = openSegment(text, "pair", p.base, homes);
	const read = finishSegment(seg, p.db, p.graph, p.base);
	if (read == null) throw new Error(`a segment did not restore: ${seg.u.problem}`);
	restoreSegment(read, p.db);
	return read;
}

test "a module restored from its segment is written again as the same segment, with the names of the module it imports" {
	const cold = new CheckedPair();
	const lib = checkOf(cold, "/s/lib.ms");
	const app = checkOf(cold, "/s/app.ms");
	const libText = segmentOf(cold, checkedModule(cold, "/s/lib.ms", lib), cold.records.get("/s/lib.ms")!);
	const appText = segmentOf(cold, checkedModule(cold, "/s/app.ms", app), cold.records.get("/s/app.ms")!);
	assert appText.includes("\nQ\t") && appText.includes("Box.");
	const warm = new CheckedPair();
	const homes = baseHomes(warm);
	const libRead = restored(warm, homes, libText);
	const appRead = restored(warm, homes, appText);
	assert dbTypeCheck(warm.db, "/s/app.ms") == appRead.module.ctx;
	assert segmentOf(warm, libRead.module, libRead.records) == libText;
	assert segmentOf(warm, appRead.module, appRead.records) == appText;
}

test "a module's segment carries its own interface fingerprint and one fingerprint per input its check read, read back as written" {
	const cold = new CheckedPair();
	const lib = checkOf(cold, "/s/lib.ms");
	const app = checkOf(cold, "/s/app.ms");
	const record = dbCheckRecord(cold.db, "/s/app.ms")!;
	const records = cold.records.get("/s/app.ms")!;
	records.iface = "own";
	for (let i = 0; i < record.kinds.length; i += 1) {
		records.edges.push(`${record.kinds[i] as int32}`);
		records.edges.push(record.paths[i]);
		records.edges.push(`fingerprint ${i}\tof`);
	}
	assert records.edges.length > 0 && records.edges.length % 3 == 0;
	const text = segmentOf(cold, checkedModule(cold, "/s/app.ms", app), records);
	const warm = new CheckedPair();
	const homes = baseHomes(warm);
	restored(warm, homes, segmentOf(cold, checkedModule(cold, "/s/lib.ms", lib), cold.records.get("/s/lib.ms")!));
	const read = restored(warm, homes, text);
	assert read.records.iface == "own" && read.records.edges.join("\n") == records.edges.join("\n");
}

test "a module checked against a restored import is the module checked against the checked import" {
	const cold = new CheckedPair();
	const lib = checkOf(cold, "/s/lib.ms");
	const app = checkOf(cold, "/s/app.ms");
	const libText = segmentOf(cold, checkedModule(cold, "/s/lib.ms", lib), cold.records.get("/s/lib.ms")!);
	const appText = segmentOf(cold, checkedModule(cold, "/s/app.ms", app), cold.records.get("/s/app.ms")!);
	const warm = new CheckedPair();
	restored(warm, baseHomes(warm), libText);
	const appAgain = checkOf(warm, "/s/app.ms");
	assert segmentOf(warm, checkedModule(warm, "/s/app.ms", appAgain), warm.records.get("/s/app.ms")!) == appText;
}

test "a segment whose import has no home, or written under another key, restores nothing" {
	const cold = new CheckedPair();
	checkOf(cold, "/s/lib.ms");
	const app = checkOf(cold, "/s/app.ms");
	const appText = segmentOf(cold, checkedModule(cold, "/s/app.ms", app), cold.records.get("/s/app.ms")!);
	const warm = new CheckedPair();
	const homes = baseHomes(warm);
	const alone = openSegment(appText, "pair", warm.base, homes);
	assert finishSegment(alone, warm.db, warm.graph, warm.base) == null;
	assert alone.u.problem.includes("Box.") && alone.u.problem.includes("has no home");
	dropSegment(alone, homes);
	assert openSegment(appText, "another key", warm.base, homes).u.problem == "a foreign or mismatched segment";
}

test "a check that moves a table no segment carries is named by the table" {
	const pair = new CheckedPair();
	const before = tableMarks(pair.db);
	checkOf(pair, "/s/lib.ms");
	checkOf(pair, "/s/app.ms");
	assert pair.moved == "";
	const after = tableMarks(pair.db);
	assert movedTable(before, after) == "";
	after[0] = `${hookChangeMark(pair.db.dispatchRegistry.instantiation) + 1}`;
	assert movedTable(before, after) == "an instance hook or its mark";
}

test "a compile-time host call with no recorded input moves a table no segment carries" {
	const pair = new CheckedPair();
	const routines = createHostRoutines();
	pair.db.routines = routines;
	const before = tableMarks(pair.db);
	noteComptimeHostCall(routines, HostCapability.Pure, "msBuildOption");
	assert movedTable(before, tableMarks(pair.db)) == "a compile-time read or a host call with no recorded input";
}

const ENUM_SOURCE = "export enum Color { Red, Green }";
const ENUM_USE_SOURCE = 'import { Color } from "./lib";\nexport function green(): string { return `${Color.Green}`; }';

test "a module's segment carries the type-bound ops its check lifted, and restores nothing where one is already lifted" {
	const cold = new CheckedPair(ENUM_SOURCE, ENUM_USE_SOURCE);
	const lib = checkOf(cold, "/s/lib.ms");
	const records = cold.records.get("/s/lib.ms")!;
	assert records.ops.length == 1 && records.ops[0].key.startsWith("toString|");
	const libText = segmentOf(cold, checkedModule(cold, "/s/lib.ms", lib), records);
	const warm = new CheckedPair(ENUM_SOURCE, ENUM_USE_SOURCE);
	const seg = openSegment(libText, "pair", warm.base, baseHomes(warm));
	assert finishSegment(seg, warm.db, warm.graph, warm.base) == null;
	assert seg.u.problem == "a type-bound op of the segment is already lifted";
}

const GENERIC_SOURCE = "export class Box<T> {\n\tv: T;\n\tconstructor(v: T) { this.v = v; }\n}";
const GENERIC_USE_SOURCE = 'import { Box } from "./lib";\nexport function three(): int32 { const b: Box<int32> = new Box<int32>(3); return b.v; }';

function scannedInstanceCount(pair: CheckedPair): int32 {
	let count = 0;
	for (const typed of instanceHookRows(pair.db.dispatchRegistry.instantiation).typed) count += typed.length;
	return count as int32;
}

test "a module's segment carries the instances its check scanned for hooks, and its restore scans them again" {
	const cold = new CheckedPair(GENERIC_SOURCE, GENERIC_USE_SOURCE);
	const lib = checkOf(cold, "/s/lib.ms");
	const app = checkOf(cold, "/s/app.ms");
	assert cold.moved != "an instance hook or its mark";
	const scans = cold.records.get("/s/app.ms")!.scans;
	assert scans.length > 0 && scans[0].owner.name == "Box";
	const libText = segmentOf(cold, checkedModule(cold, "/s/lib.ms", lib), cold.records.get("/s/lib.ms")!);
	const appText = segmentOf(cold, checkedModule(cold, "/s/app.ms", app), cold.records.get("/s/app.ms")!);
	const warm = new CheckedPair(GENERIC_SOURCE, GENERIC_USE_SOURCE);
	const homes = baseHomes(warm);
	restored(warm, homes, libText);
	const before = scannedInstanceCount(warm);
	const appRead = restored(warm, homes, appText);
	assert appRead.records.scans.length == scans.length && scannedInstanceCount(warm) == before + scans.length;
}

const HOOKED_SOURCE = "export class Bag<T> {\n\tn: T;\n\tconstructor(n: T) { this.n = n; }\n\tonDestroy(): void {}\n}";
const HOOKED_USE_SOURCE = 'import { Bag } from "./lib";\nexport function size(b: Bag<int32>): int32 { return b.n; }';

test "a segment holding an instance no hook marks yet, of a class that declares one, is refused" {
	const cold = new CheckedPair(HOOKED_SOURCE, HOOKED_USE_SOURCE);
	checkOf(cold, "/s/lib.ms");
	const app = checkOf(cold, "/s/app.ms");
	const u = new StdUnitInput(cold.db, cold.graph, cold.base);
	u.keyText = "pair";
	assert writeModuleSegment(u, checkedModule(cold, "/s/app.ms", app), cold.records.get("/s/app.ms")!).refusal == "an instance a later hook could mark";
}

const STRUCT_SOURCE = "export struct Pt {\n\tx: int32;\n}";
const STRUCT_USE_SOURCE = 'import { Pt } from "./lib";\nexport function first(p: Pt | null): int32 { return p != null ? p.x : 0; }';

test "a module's segment carries the Maybe types its check cached, and its restore caches them again" {
	const cold = new CheckedPair(STRUCT_SOURCE, STRUCT_USE_SOURCE);
	const lib = checkOf(cold, "/s/lib.ms");
	const app = checkOf(cold, "/s/app.ms");
	const maybes = cold.records.get("/s/app.ms")!.maybes;
	assert maybes.length > 0;
	const libText = segmentOf(cold, checkedModule(cold, "/s/lib.ms", lib), cold.records.get("/s/lib.ms")!);
	const appText = segmentOf(cold, checkedModule(cold, "/s/app.ms", app), cold.records.get("/s/app.ms")!);
	const warm = new CheckedPair(STRUCT_SOURCE, STRUCT_USE_SOURCE);
	const homes = baseHomes(warm);
	restored(warm, homes, libText);
	const appRead = restored(warm, homes, appText);
	assert appRead.records.maybes.length == maybes.length;
	for (const entry of appRead.records.maybes) assert createMaybeType(entry.type.typeReturn!) == entry.type;
}

const UNION_SOURCE = "export struct Pick = match (ok: boolean) {\n\ttrue => { x: int32 },\n\tfalse => { y: int32 },\n};";
const UNION_USE_SOURCE = 'import { Pick } from "./lib";\nexport function first(p: Pick): int32 { return p.ok ? p.x : p.y; }';

test "a module's segment carries the union variants its check registered, and its restore registers them again" {
	const cold = new CheckedPair(UNION_SOURCE, UNION_USE_SOURCE);
	const lib = checkOf(cold, "/s/lib.ms");
	const app = checkOf(cold, "/s/app.ms");
	const variants = cold.records.get("/s/lib.ms")!.duVariants.length + cold.records.get("/s/app.ms")!.duVariants.length;
	assert variants > 0;
	const libText = segmentOf(cold, checkedModule(cold, "/s/lib.ms", lib), cold.records.get("/s/lib.ms")!);
	const appText = segmentOf(cold, checkedModule(cold, "/s/app.ms", app), cold.records.get("/s/app.ms")!);
	const warm = new CheckedPair(UNION_SOURCE, UNION_USE_SOURCE);
	const homes = baseHomes(warm);
	const before = duVariantMark();
	restored(warm, homes, libText);
	restored(warm, homes, appText);
	assert duVariantMark() == before + variants;
}

const DEFAULT_SOURCE = "export function scaled(x: int32, by: int32 = 3): int32 { return x * by; }";
const DEFAULT_USE_SOURCE = 'import { scaled } from "./lib";\nexport function six(): int32 { return scaled(2); }';

test "a module's segment carries the defaults its check noted, and its restore notes them again" {
	const cold = new CheckedPair(DEFAULT_SOURCE, DEFAULT_USE_SOURCE);
	const lib = checkOf(cold, "/s/lib.ms");
	const app = checkOf(cold, "/s/app.ms");
	const libText = segmentOf(cold, checkedModule(cold, "/s/lib.ms", lib), cold.records.get("/s/lib.ms")!);
	const appText = segmentOf(cold, checkedModule(cold, "/s/app.ms", app), cold.records.get("/s/app.ms")!);
	const warm = new CheckedPair(DEFAULT_SOURCE, DEFAULT_USE_SOURCE);
	const homes = baseHomes(warm);
	const libRead = restored(warm, homes, libText);
	const appRead = restored(warm, homes, appText);
	const checked = [...libRead.records.defaults.checked, ...appRead.records.defaults.checked];
	assert checked.length > 0;
	for (const def of checked) assert defaultCheckedAtDeclaration(warm.db.dispatchRegistry.defaults, def);
}

const EXTENSION_SOURCE = "export class Crate {\n\tv: int32 = 0;\n}\nexport function bumpCrate(this c: Crate, by: int32): int32 { return c.v + by; }";
const EXTENSION_USE_SOURCE = 'import { Crate, bumpCrate } from "./lib";\nexport function three(): int32 { return new Crate().bumpCrate(3); }';

test "a module's segment carries the routine flags its check decoded first, read back as written" {
	const cold = new CheckedPair(EXTENSION_SOURCE, EXTENSION_USE_SOURCE);
	const lib = checkOf(cold, "/s/lib.ms");
	const records = cold.records.get("/s/lib.ms")!;
	assert records.flagKeys.length + records.flagTextKeys.length > 0;
	const libText = segmentOf(cold, checkedModule(cold, "/s/lib.ms", lib), records);
	const warm = new CheckedPair(EXTENSION_SOURCE, EXTENSION_USE_SOURCE);
	const libRead = restored(warm, baseHomes(warm), libText);
	assert libRead.records.flagKeys.join("\n") == records.flagKeys.join("\n") && libRead.records.flagTextKeys.join("\n") == records.flagTextKeys.join("\n");
}
