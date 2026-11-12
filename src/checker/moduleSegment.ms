import { ModuleGraph, findModule } from "../module/graph";
import { hashContent } from "../utils/contentHash";
import { MapEntry, createMapProvider, loadModuleGraph } from "../module/loader";
import { escapeP, startRow, closeOver, emitObjectRows, readObjectRow, linkTypesAndSymbols, linkNodes, HomeTable, DefinedNames, ownedSymCount, definedNames, homeDefined, forgetDefined } from "./rowCodec";
import {
	UnitOut, UnitIn, StdUnitInput, StdUnitModule,
	fail, begin, end, putInt, putBool, putText, putTexts, putIntList, putSym, addExt, extRef, identRef,
	putExtensionMethods, putModuleExports, putModuleRecord, putContext,
	miss, row, close, getI32, getCount, getBool, getText, getTexts, getIntList, getSym, extAt, identAt,
	readExtensionMethods, readModuleExports, readModuleRecord, readContext,
	engineMark,
} from "./stdUnit";
import { CheckerContext, ModuleExports, ExtensionRegistry, createContextWithCache, registerExtension, updateModuleExports, dispatchRecordMethod, startDispatchCapture, endDispatchCapture, moduleItemId, moduleItemPaths, errorCount, defaultsCount, decodedRoutineFlagTextCount } from "./context";
import { decodedRoutineFlagCount } from "./symbol";
import { wellKnownTypes, maybeCacheSize, duVariantMark, heldNoteMark, heldBySymCount } from "./types";
import { instanceHookCount, localGenericCount } from "./instantiate";
import { forwardTablesPending } from "./resolvePass";
import { opMark, opCanonCount } from "../codegen/c/types";
import { linkFlags, linkObjects } from "../utils/linkState";
import { DispatchRecords } from "./dispatchRegistry";
import { getIdentId } from "./idents";
import { importedExtensionRegistry, preludeContextFor } from "./checkPass";
import { TransAmDb, createTransAmDb, dbBindGraph, dbTypeCheck, dbCheckRecord, dbRestoreCheck } from "../compiler/transam/index";

export class SegmentGroups {
	members: string[][] = [];
	keys: string[] = [];
	groupOf: HashMap<string, int32> = new HashMap<string, int32>();
}

class GroupWalk {
	graph: ModuleGraph;
	order: HashMap<string, int32> = new HashMap<string, int32>();
	low: HashMap<string, int32> = new HashMap<string, int32>();
	open: string[] = [];
	isOpen: HashSet<string> = new HashSet<string>();
	groups: string[][] = [];

	constructor(graph: ModuleGraph) {
		this.graph = graph;
	}
}

function importedPaths(graph: ModuleGraph, path: string): string[] {
	const mod = findModule(graph, path);
	const out: string[] = [];
	if (mod == null) return out;
	for (const entry of mod.imports) {
		const target = entry.sourcePath;
		if (target != "" && findModule(graph, target) != null) out.push(target);
	}
	return out;
}

function visit(walk: GroupWalk, path: string): void {
	const index = walk.order.size as int32;
	walk.order.set(path, index);
	walk.low.set(path, index);
	walk.open.push(path);
	walk.isOpen.add(path);
	for (const target of importedPaths(walk.graph, path)) {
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

function groupKey(
	graph: ModuleGraph,
	baseKey: string,
	group: string[],
	out: SegmentGroups,
): string {
	const own = out.keys.length as int32;
	const parts: string[] = [baseKey];
	const below = new HashSet<string>();
	for (const path of [...group].sort()) {
		const mod = findModule(graph, path)!;
		const imports: string[] = [];
		for (const entry of mod.imports) {
			imports.push(`${entry.sourceSpecifier}=${entry.sourcePath}`);
			const at = out.groupOf.get(entry.sourcePath);
			if (at != null && at != own) below.add(out.keys[at]);
		}
		parts.push(`${path}\t${hashContent(mod.rawSource)}\t${imports.join(",")}`);
	}
	const belowKeys: string[] = [];
	for (const key of below) belowKeys.push(key);
	parts.push(belowKeys.sort().join(","));
	return hashContent(parts.join("\n"));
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
		const key = groupKey(graph, baseKey, group, out);
		out.members.push(inLoadOrder(graph, group));
		out.keys.push(key);
	}
	return out;
}

const TABLES_NO_SEGMENT_CARRIES: string[] = [
	"decoded routine flags", "the Maybe cache", "DU variants", "defaults checked at a declaration", "instance hooks",
	"held slots", "symbols held beyond a call", "type-bound ops", "op canon keys", "link flags", "a well-known type",
	"C tags", "the compile-time engine", "files read at compile time", "local generics", "forward type tables",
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
		`${decodedRoutineFlagCount() + decodedRoutineFlagTextCount()}`, `${maybeCacheSize()}`, `${duVariantMark()}`, `${defaultsCount()}`, `${instanceHookCount()}`,
		`${heldNoteMark()}`, `${heldBySymCount()}`, `${opMark()}`, `${opCanonCount()}`, `${linkFlags().size + linkObjects().size}`, `${wellKnownShape()}`,
		`${db.exportRegistry.cTags.size}`, engineMark(), `${db.externalReads.paths.length}`, `${localGenericCount()}`, `${forwardTablesPending()}`,
	];
}

export function movedTable(before: string[], after: string[]): string {
	for (let i = 0; i < TABLES_NO_SEGMENT_CARRIES.length; i += 1) {
		if (before[i] != after[i]) return TABLES_NO_SEGMENT_CARRIES[i];
	}
	return "";
}

const SEGMENT_MAGIC = "MSSG1";

function segmentHeader(keyText: string): string {
	return `${SEGMENT_MAGIC}\nK\t${escapeP(keyText)}\n`;
}

export class SegmentWritten {
	refusal: string = "";
	text: string = "";
}

function putSegment(o: UnitOut, u: StdUnitInput, m: StdUnitModule, reg: ExtensionRegistry, exports: ModuleExports, dispatch: DispatchRecords): void {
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
	putContext(o, m.ctx, false, u);
	o.begin(".");
	o.end();
	if (o.emitting && o.identNames != null && o.identNames.length != interned) o.fail("a name was interned after the names were written");
}

export function writeModuleSegment(u: StdUnitInput, m: StdUnitModule, dispatch: DispatchRecords): SegmentWritten {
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
		putSegment(o, u, m, reg, exports, dispatch);
		o.w.closeOver();
		o.emitting = true;
		o.lines = [SEGMENT_MAGIC, `K\t${escapeP(u.keyText)}`];
		o.w.emitObjectRows(o.lines);
		putSegment(o, u, m, reg, exports, dispatch);
	} catch (e) {
		o.fail(`the writer threw: ${(e as Error).message}`);
	}
	out.refusal = o.problem;
	if (o.problem == "") out.text = o.lines.join("\n");
	return out;
}

export class SegmentIn {
	u: UnitIn;
	names: DefinedNames = new DefinedNames();
	items: HashMap<int32, int32> = new HashMap<int32, int32>();

	constructor(body: string) {
		this.u = new UnitIn(body);
	}
}

export class SegmentRead {
	module: StdUnitModule;
	exports: ModuleExports;
	dispatch: DispatchRecords;

	constructor(module: StdUnitModule, exports: ModuleExports, dispatch: DispatchRecords) {
		this.module = module;
		this.exports = exports;
		this.dispatch = dispatch;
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

export function openSegment(body: string, keyText: string, base: CheckerContext, homes: HomeTable): SegmentIn {
	const seg = new SegmentIn(body);
	const header = segmentHeader(keyText);
	if (!body.startsWith(header)) {
		seg.u.miss("a foreign or mismatched segment");
		return seg;
	}
	seg.u.rd.pos = header.byteLength as int32;
	seg.u.objs.homes = homes;
	try {
		readNames(seg, base, homes);
	} catch (e) {
		seg.u.miss(`the reader threw: ${(e as Error).message}`);
	}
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
	const dispatch: DispatchRecords = { classSyms: [], methodNames: [], methodSyms: [] };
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
	return new SegmentRead(m, exports, dispatch);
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
	for (let i = 0; i < read.dispatch.methodSyms.length; i += 1) {
		dispatchRecordMethod(db.dispatchRegistry, read.dispatch.classSyms[i], read.dispatch.methodNames[i], read.dispatch.methodSyms[i]);
	}
	dbRestoreCheck(db, m.path, m.ctx, m.program, m.record);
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

test "a group's key follows its members and what they import, not its importers" {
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
	assert keyOf(cycleEdited, "/p/a.ms") != keyOf(first, "/p/a.ms");
	assert keyOf(first, "/p/b.ms") == keyOf(first, "/p/c.ms");
}

test "another base key gives every group another key" {
	const graph = chainWithCycle("export const a = b;", "export const c = 2;");
	const one = segmentGroups(graph, "base");
	const other = segmentGroups(graph, "other base");
	assert keyOf(one, "/p/a.ms") != keyOf(other, "/p/a.ms");
	assert keyOf(one, "/p/b.ms") != keyOf(other, "/p/b.ms");
}

const LIB_SOURCE = "export class Box {\n\tv: int32 = 0;\n\tget(): int32 { return this.v; }\n}\nexport function two(): int32 { return 2; }";
const APP_SOURCE = 'import { Box, two } from "./lib";\nexport function four(b: Box): int32 { return two() + two() + b.get(); }';

class CheckedPair {
	graph: ModuleGraph;
	db: TransAmDb;
	base: CheckerContext;
	records: HashMap<string, DispatchRecords> = new HashMap<string, DispatchRecords>();
	moved: string = "";

	constructor() {
		const entries: MapEntry[] = [
			{ entryPath: "/s/lib.ms", entrySource: LIB_SOURCE },
			{ entryPath: "/s/app.ms", entrySource: APP_SOURCE },
		];
		this.graph = loadModuleGraph("/s/app.ms", createMapProvider(entries));
		this.db = createTransAmDb(100);
		this.graph.dispatchRegistry = this.db.dispatchRegistry;
		this.base = preludeContextFor(this.db.stdPath, ".cms", this.db.dispatchRegistry);
		this.db.preludeCtx = this.base;
		dbBindGraph(this.db, this.graph);
	}
}

function checkOf(p: CheckedPair, path: string): CheckerContext {
	const before = tableMarks(p.db);
	const outer = startDispatchCapture(p.db.dispatchRegistry);
	const ctx = dbTypeCheck(p.db, path);
	p.records.set(path, endDispatchCapture(p.db.dispatchRegistry, outer));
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

function segmentOf(p: CheckedPair, m: StdUnitModule, dispatch: DispatchRecords): string {
	const path = m.path;
	const u = new StdUnitInput(p.db, p.graph, p.base);
	u.keyText = "pair";
	const written = writeModuleSegment(u, m, dispatch);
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
	const twice = homes.homeDefined(o.w.definedNames(), o.w.syms, o.w.types);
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
	assert segmentOf(warm, libRead.module, libRead.dispatch) == libText;
	assert segmentOf(warm, appRead.module, appRead.dispatch) == appText;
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
	after[2] = `${duVariantMark() + 1}`;
	assert movedTable(before, after) == "DU variants";
}
