// Raiser chunks — the per-module unit of a program, their canonical bytes, and the linker that builds one RaiserModule from them (docs/HCR.md keys).

import { RaiserOpcode, RaiserInstruction, RaiserRegClass, RaiserCallShape, RaiserSlotShape, LAST_RAISER_OPCODE, raiserABC, raiserABx } from "./bytecode";
import { RaiserValue, RaiserValueKind, RaiserClassType, RaiserConst, createClassType, setClassPlacement, raiserInt, raiserFloat, raiserBool, raiserNil, constValueOf, constTextOf } from "./value";
import { RaiserFunction, RaiserModule, RaiserExport, RaiserModuleRecord, RaiserInlineSite, createRaiserFunction, createRaiserModule, adoptClassTypes } from "./module";
import { RaiserCopyPlan, RaiserCopyKind } from "./valueCopy";
import { MemKind } from "./layout";
import { wellFormedPrefix } from "std/core/string/utf8Repair";
import { decodeUtf8 } from "std/core/typed/utf8";
import { utf8String } from "std/core/string/bytes";
import { Buffer } from "std/core/buffer";

export const CHUNK_IMPORT_BASE: int32 = 32768;
export const CHUNK_MAGIC = "RCK12";

// The code a function was compiled to before layout, with what layout and the linker read beside it.
export interface RaiserFunctionSource {
	name: string;
	code: RaiserInstruction[];
	constants: RaiserConst[];
	arity: number;
	regCount: int32;
	classes: RaiserRegClass[];
	inlineSites: RaiserInlineSite[];
	callShape: RaiserCallShape | null;
	copyPlans: RaiserCopyPlan[];
	classTypes: RaiserClassType[];
	routineRefs: int32[];
	hostSignatures: string[];   // name, signature pairs of the host routines an embedder supplies that this code calls
}

// A class key keeps one id for the life of the image, so a class compiled into a live image
// after its ancestors carries the ancestors' ids.
export function classIdOf(ids: Map<string, int64>, key: string): int64 {
	const known = ids.get(key);
	if (known != null) return known;
	const id = ids.size + 1;
	ids.set(key, id);
	return id;
}

export enum RaiserChunkRef {
	Routine,
	Global,
	Init,
	Deinit,
}

export interface RaiserChunkImport {
	kind: RaiserChunkRef;
	module: string;   // the owning chunk; "" for a carried copy, which the chunk itself holds
	symbol: string;
	key: string;
}

export interface RaiserChunkExport {
	kind: RaiserChunkRef;
	module: string;   // "" for the exporting chunk
	symbol: string;
	key: string;
	local: int32;     // a function or global slot of this chunk; an import slot makes the export an alias
}

export interface RaiserChunkFunction {
	source: RaiserFunctionSource;
	copyKey: string;   // "" for a routine this chunk owns; otherwise every chunk that needs it carries one
}

export interface RaiserChunkGlobal {
	init: RaiserValue;
	copyKey: string;  // "" for a global this chunk owns; a carried copy's state is one global per key
	symbol: string;   // an owned global's name and type key, its identity across reloads (docs/HCR.md §Per-symbol registry)
	key: string;
}

export interface RaiserChunkLayout {
	name: string;
	key: string;   // the fields in order with their types, inherited ones included (docs/HCR.md §TypeInfo across reloads)
}

export interface RaiserChunk {
	id: string;
	library: boolean;
	functions: RaiserChunkFunction[];
	imports: RaiserChunkImport[];        // function slot CHUNK_IMPORT_BASE + i
	globals: RaiserChunkGlobal[];
	globalImports: RaiserChunkImport[];  // global slot CHUNK_IMPORT_BASE + i
	classes: string[];                   // class id i + 1
	exports: RaiserChunkExport[];
	init: int32;
	deinit: int32;
	layouts: RaiserChunkLayout[];   // each class, interface and struct the module declares
	beforeReload: int32[];          // the module's @beforeReload routines, as function slots
	afterReload: int32[];
}

export interface RaiserProgramRecord {
	name: string;
	init: int32;   // a function slot of the program chunk; -1 for a module initialized at startup
	requested: int32[];
	hasTLA: boolean;
}

export interface RaiserChunkSet {
	chunks: RaiserChunk[];   // one per module, in load order
	program: RaiserChunk;
	entry: int32;
	records: RaiserProgramRecord[];
	exports: RaiserExport[];   // funcIdx and global are slots of the program chunk
}


export interface LinkNode {
	chunk: int32;
	local: int32;
}

// The tables of a running program a link over it reuses (docs/HCR.md §Per-symbol registry): a function of an unchanged
// chunk keeps its index, a global keeps its slot by identity, and the rest is numbered after what the program holds.
export interface RaiserRunningTables {
	functionCount: int32;
	globalCount: int32;
	placed: HashMap<string, int32[]>;   // per unchanged chunk id, the index of each of its functions, -1 for one never linked
	globals: HashMap<string, int32>;    // a global's identity → its slot
	classIds: Map<string, int64>;
}

export interface RaiserChunkLink {
	module: RaiserModule;   // the whole program; empty for a link over a running one
	order: LinkNode[];   // the reached functions, depth first from the entry
	set: RaiserChunkSet;
	all: RaiserChunk[];
	exports: HashMap<string, LinkNode>;
	exportOf: HashMap<string, string>;   // a function node → the first export naming it
	copies: HashMap<string, LinkNode>;
	globalSlots: int32[][];
	funcIndex: HashMap<string, int32>;
	added: RaiserFunction[];         // the functions this link numbers after the running ones
	addedGlobals: RaiserValue[];     // the initial values of the globals it numbers after the running ones
	placed: HashMap<string, int32[]>;
	globalIds: HashMap<string, int32>;
	cells: HashMap<string, int32>;   // a reached function's identity → its index
	entry: int32;
	records: RaiserModuleRecord[];
	programExports: RaiserExport[];
	classIds: Map<string, int64>;
}

export function nodeName(n: LinkNode): string {
	return `${n.chunk}:${n.local}`;
}

export function chunkRefKey(kind: RaiserChunkRef, module: string, symbol: string, key: string): string {
	return `${kind as int32}|${module}|${symbol}|${key}`;
}

function indexExports(ls: RaiserChunkLink): void {
	for (let ci: int32 = 0; ci < ls.all.length; ci += 1) {
		const c = ls.all[ci];
		for (const e of c.exports) {
			const named = chunkRefKey(e.kind, e.module != "" ? e.module : c.id, e.symbol, e.key);
			if (ls.exports.has(named)) throw new Error(`internal: two chunks export ${named}`);
			ls.exports.set(named, { chunk: ci, local: e.local });
			const node = nodeName({ chunk: ci, local: e.local });
			if (e.kind != RaiserChunkRef.Global && e.local < CHUNK_IMPORT_BASE && !ls.exportOf.has(node)) ls.exportOf.set(node, named);
		}
		for (let fi: int32 = 0; fi < c.functions.length; fi += 1) {
			const key = c.functions[fi].copyKey;
			if (key != "" && !ls.copies.has(key)) ls.copies.set(key, { chunk: ci, local: fi });
		}
	}
}

export function resolveFunc(ls: RaiserChunkLink, chunk: int32, operand: int32, depth: int32 = 0): LinkNode {
	if (depth > 8) throw new Error(`internal: chunk exports alias each other in a loop at ${ls.all[chunk].id}:${operand}`);
	const c = ls.all[chunk];
	if (operand < CHUNK_IMPORT_BASE) {
		if (operand < 0 || operand >= c.functions.length) throw new Error(`internal: chunk ${c.id} names function ${operand} of ${c.functions.length}`);
		const key = c.functions[operand].copyKey;
		if (key != "") return ls.copies.get(key)!;
		return { chunk, local: operand };
	}
	const imp = c.imports[operand - CHUNK_IMPORT_BASE];
	if (imp.module == "" && imp.kind == RaiserChunkRef.Routine) {
		const copy = ls.copies.get(imp.symbol);
		if (copy == null) throw new Error(`internal: no chunk carries ${imp.symbol}`);
		return copy!;
	}
	const target = ls.exports.get(chunkRefKey(imp.kind, imp.module, imp.symbol, imp.key));
	if (target == null) throw new Error(`internal: chunk ${c.id} imports ${imp.module}::${imp.symbol} (${imp.key}), which no chunk exports`);
	return resolveFunc(ls, target.chunk, target.local, depth + 1);
}

function resolveGlobalSlot(ls: RaiserChunkLink, chunk: int32, operand: int32): int32 {
	const c = ls.all[chunk];
	if (operand < CHUNK_IMPORT_BASE) return ls.globalSlots[chunk][operand];
	const imp = c.globalImports[operand - CHUNK_IMPORT_BASE];
	const target = ls.exports.get(chunkRefKey(RaiserChunkRef.Global, imp.module, imp.symbol, imp.key));
	if (target == null) throw new Error(`internal: chunk ${c.id} imports global ${imp.module}::${imp.symbol} (${imp.key}), which no chunk exports`);
	return resolveGlobalSlot(ls, target.chunk, target.local);
}

function relocatedClassId(ls: RaiserChunkLink, chunk: int32, local: int64): int64 {
	const classes = ls.all[chunk].classes;
	if (local < 1 || local > classes.length) throw new Error(`internal: chunk ${ls.all[chunk].id} names class ${local} of ${classes.length}`);
	return classIdOf(ls.classIds, classes[(local - 1) as int32]);
}

function relocatedPackedKey(ls: RaiserChunkLink, chunk: int32, packed: int64): int64 {
	return relocatedClassId(ls, chunk, packed >> 6) * 64 + (packed & 63);
}

// A union conversion plan names each class member as `c<packed key>` between `+`/`-` and `;`.
function relocatedPlan(ls: RaiserChunkLink, chunk: int32, plan: string): string {
	let out = "";
	let at = 0;
	while (at < plan.length) {
		const sign = plan.charAt(at);
		const semi = plan.indexOf(";", at);
		const colon = plan.indexOf(":", semi);
		const len = plan.slice(semi + 1, colon).parseInt() as int32;
		const token = plan.slice(at + 1, semi);
		const shown = plan.slice(colon + 1, colon + 1 + len);
		const moved = token.startsWith("c") ? "c" + relocatedPackedKey(ls, chunk, token.slice(1, token.length).parseInt() as int64).toString() : token;
		out += sign + moved + ";" + shown.length.toString() + ":" + shown;
		at = colon + 1 + len;
	}
	return out;
}

export function functionEdges(ls: RaiserChunkLink, n: LinkNode): LinkNode[] {
	const f = ls.all[n.chunk].functions[n.local].source;
	const out: LinkNode[] = [];
	for (const inst of f.code) {
		if (inst.op == RaiserOpcode.Call || inst.op == RaiserOpcode.CallDirect) out.push(resolveFunc(ls, n.chunk, inst.b as int32));
	}
	for (const ci of f.routineRefs) out.push(resolveFunc(ls, n.chunk, constValueOf(f.constants[ci]).intVal as int32));
	for (const t of f.classTypes) {
		if (t.destroyFn >= 0) out.push(resolveFunc(ls, n.chunk, t.destroyFn));
	}
	return out;
}

function relocatedClassType(ls: RaiserChunkLink, chunk: int32, t: RaiserClassType): RaiserClassType {
	const display: int64[] = [];
	for (const id of t.display) display.push(relocatedClassId(ls, chunk, id));
	const moved = createClassType(t.name, t.depth, display, t.fields.slice(0), t.kinds.slice(0));
	const p = t.placement;
	setClassPlacement(moved, { offsets: p.offsets.slice(0), mems: p.mems.slice(0), maybePresent: p.maybePresent.slice(0), extents: p.extents.slice(0), held: p.held.slice(0), size: p.size }, t.maybeValues.slice(0));
	for (let i = 0; i < t.cyclic.length && i < moved.cyclic.length; i += 1) moved.cyclic[i] = t.cyclic[i];
	for (let i = 0; i < t.uncounted.length && i < moved.uncounted.length; i += 1) moved.uncounted[i] = t.uncounted[i];
	moved.destroyFn = t.destroyFn >= 0 ? ls.funcIndex.get(nodeName(resolveFunc(ls, chunk, t.destroyFn)))! : -1;
	moved.ownedCycle = t.ownedCycle;
	moved.dropRunsHook = t.dropRunsHook;
	return moved;
}

function linkFunction(ls: RaiserChunkLink, n: LinkNode, name: string): RaiserFunction {
	const f = ls.all[n.chunk].functions[n.local].source;
	const constants: RaiserConst[] = f.constants.slice(0);
	const classKeys: int32[] = [];
	const plans: int32[] = [];
	const code: RaiserInstruction[] = [];
	for (const inst of f.code) {
		const moved = raiserABC(inst.op, inst.a, inst.b, inst.c);
		moved.line = inst.line;
		moved.slot = inst.slot;
		moved.place = inst.place;
		moved.site = inst.site;
		if (inst.op == RaiserOpcode.Call || inst.op == RaiserOpcode.CallDirect) {
			moved.b = ls.funcIndex.get(nodeName(resolveFunc(ls, n.chunk, inst.b as int32)))!;
		} else if (inst.op == RaiserOpcode.LoadGlobal || inst.op == RaiserOpcode.StoreGlobal) {
			moved.b = resolveGlobalSlot(ls, n.chunk, inst.b as int32);
		} else if (inst.op == RaiserOpcode.AddrGlobal) {
			const slot = resolveGlobalSlot(ls, n.chunk, (inst.b * 256 + inst.c) as int32);
			const abx = raiserABx(inst.op, inst.a, slot);
			moved.b = abx.b;
			moved.c = abx.c;
		} else if (inst.op == RaiserOpcode.InstanceOf) {
			if (!classKeys.includes(inst.c as int32)) classKeys.push(inst.c as int32);
		} else if (inst.op == RaiserOpcode.BrNotInstance) {
			if (!classKeys.includes(inst.b as int32)) classKeys.push(inst.b as int32);
		} else if (inst.op == RaiserOpcode.ObjConv) {
			if (!classKeys.includes(inst.b as int32)) classKeys.push(inst.b as int32);
		} else if (inst.op == RaiserOpcode.UnionConv) {
			if (!plans.includes(inst.b as int32)) plans.push(inst.b as int32);
		}
		code.push(moved);
	}
	for (const ci of classKeys) constants[ci] = raiserInt(relocatedPackedKey(ls, n.chunk, constValueOf(f.constants[ci]).intVal));
	for (const ci of plans) constants[ci] = relocatedPlan(ls, n.chunk, constTextOf(f.constants[ci]));
	for (const ci of f.routineRefs) constants[ci] = raiserInt(ls.funcIndex.get(nodeName(resolveFunc(ls, n.chunk, constValueOf(f.constants[ci]).intVal as int32)))! as int64);
	const linked = createRaiserFunction(name, code, constants, f.arity, 0, f.regCount, f.classes, f.inlineSites, f.callShape);
	linked.copyPlans = f.copyPlans;
	const types: RaiserClassType[] = [];
	for (const t of f.classTypes) types.push(relocatedClassType(ls, n.chunk, t));
	adoptClassTypes(linked, types);
	return linked;
}

function functionName(ls: RaiserChunkLink, n: LinkNode): string {
	const c = ls.all[n.chunk];
	const ordinal = n.chunk;
	if (n.chunk < ls.set.chunks.length) {
		if (n.local == c.init) return `__init_${ordinal}`;
		if (n.local == c.deinit) return `__deinit_${ordinal}`;
	}
	return c.functions[n.local].source.name;
}

// A global's identity across reloads: a carried copy's key, or the owning chunk with the global's name and type key.
export function globalIdentity(c: RaiserChunk, g: RaiserChunkGlobal): string {
	return g.copyKey != "" ? `copy|${g.copyKey}` : `${c.id}|${g.symbol}|${g.key}`;
}

// A function's identity across reloads, "" for one that keeps its generation (a lifted lambda, a packed body).
export function functionIdentity(ls: RaiserChunkLink, n: LinkNode): string {
	const c = ls.all[n.chunk];
	const copyKey = c.functions[n.local].copyKey;
	if (copyKey != "") return `copy|${copyKey}`;
	if (n.chunk == ls.all.length - 1 && n.local == ls.set.entry) return "entry";
	return ls.exportOf.get(nodeName(n)) ?? "";
}

function linkGlobals(ls: RaiserChunkLink, over: RaiserRunningTables | null): void {
	const base = over != null ? over!.globalCount : 0;
	for (const c of ls.all) {
		const slots: int32[] = [];
		for (const g of c.globals) {
			const identity = globalIdentity(c, g);
			const known = ls.globalIds.get(identity);
			if (known != null) {
				if (g.copyKey == "") throw new Error(`internal: chunk ${c.id} declares global ${g.symbol} (${g.key}) twice`);
				slots.push(known);
				continue;
			}
			const kept = over != null ? over!.globals.get(identity) : null;
			let slot: int32 = 0;
			if (kept != null) slot = kept;
			else {
				slot = (base + ls.addedGlobals.length) as int32;
				ls.addedGlobals.push(g.init);
			}
			ls.globalIds.set(identity, slot);
			slots.push(slot);
		}
		ls.globalSlots.push(slots);
	}
}

function heldIndex(ls: RaiserChunkLink, over: RaiserRunningTables | null, n: LinkNode): int32 {
	if (over == null) return -1;
	const held = over!.placed.get(ls.all[n.chunk].id);
	return held != null && n.local < held!.length ? held![n.local] : -1;
}

// Links a chunk set into one program, or, over a running program's tables, into the functions and globals a reload adds.
export function linkChunks(set: RaiserChunkSet, over: RaiserRunningTables | null = null, reachOnly: boolean = false): RaiserChunkLink {
	const all: RaiserChunk[] = set.chunks.slice(0);
	all.push(set.program);
	const programAt = (all.length - 1) as int32;
	const ls: RaiserChunkLink = { module: createRaiserModule("project", [], 0), order: [], set, all, exports: new HashMap<string, LinkNode>(), exportOf: new HashMap<string, string>(), copies: new HashMap<string, LinkNode>(), globalSlots: [], funcIndex: new HashMap<string, int32>(), added: [], addedGlobals: [], placed: new HashMap<string, int32[]>(), globalIds: new HashMap<string, int32>(), cells: new HashMap<string, int32>(), entry: -1, records: [], programExports: [], classIds: over != null ? over!.classIds : new Map<string, int64>() };
	indexExports(ls);
	linkGlobals(ls, over);

	const roots: LinkNode[] = [{ chunk: programAt, local: set.entry }];
	for (const r of set.records) if (r.init >= 0) roots.push(resolveFunc(ls, programAt, r.init));
	for (const e of set.exports) if (e.funcIdx >= 0) roots.push(resolveFunc(ls, programAt, e.funcIdx));
	for (let ci: int32 = 0; ci < all.length; ci += 1) {
		for (const at of all[ci].beforeReload) roots.push({ chunk: ci, local: at });
		for (const at of all[ci].afterReload) roots.push({ chunk: ci, local: at });
	}
	const reached = new HashSet<string>();
	const order: LinkNode[] = [];
	const stack: LinkNode[] = [];
	for (let i = roots.length - 1; i >= 0; i -= 1) stack.push(roots[i]);
	while (stack.length > 0) {
		const n = stack.pop()!;
		if (reached.has(nodeName(n))) continue;
		reached.add(nodeName(n));
		order.push(n);
		const edges = functionEdges(ls, n);
		for (let i = edges.length - 1; i >= 0; i -= 1) stack.push(edges[i]);
	}

	const base = over != null ? over!.functionCount : 0;
	const fresh: LinkNode[] = [];
	for (let ci: int32 = 0; ci < all.length; ci += 1) {
		const indices: int32[] = [];
		for (let fi: int32 = 0; fi < all[ci].functions.length; fi += 1) {
			const n: LinkNode = { chunk: ci, local: fi };
			if (!reached.has(nodeName(n))) {
				indices.push(-1);
				continue;
			}
			let index = heldIndex(ls, over, n);
			if (index < 0) {
				index = (base + fresh.length) as int32;
				fresh.push(n);
			}
			ls.funcIndex.set(nodeName(n), index);
			indices.push(index);
			const identity = functionIdentity(ls, n);
			if (identity != "") ls.cells.set(identity, index);
		}
		ls.placed.set(all[ci].id, indices);
	}
	if (!reachOnly) for (const n of fresh) ls.added.push(linkFunction(ls, n, functionName(ls, n)));

	ls.entry = ls.funcIndex.get(nodeName({ chunk: programAt, local: set.entry }))!;
	for (const r of set.records) {
		ls.records.push({ name: r.name, init: r.init >= 0 ? ls.funcIndex.get(nodeName(resolveFunc(ls, programAt, r.init)))! : -1, requested: r.requested, hasTLA: r.hasTLA });
	}
	for (const e of set.exports) {
		ls.programExports.push({ name: e.name, funcIdx: e.funcIdx >= 0 ? ls.funcIndex.get(nodeName(resolveFunc(ls, programAt, e.funcIdx)))! : -1, arity: e.arity, sinks: e.sinks, global: e.global >= 0 ? resolveGlobalSlot(ls, programAt, e.global) : -1 });
	}
	ls.order = order;
	if (over != null || reachOnly) return ls;
	const linked = createRaiserModule("project", ls.added, ls.entry, ls.classIds);
	linked.globalCount = ls.addedGlobals.length as int32;
	linked.globalInit = ls.addedGlobals;
	linked.records = ls.records;
	linked.exports = ls.programExports;
	ls.module = linked;
	return ls;
}

export class ChunkWriter {
	bytes: uint8[] = [];
}

export function putByte(w: ChunkWriter, b: int32): void {
	w.bytes.push((b & 255) as uint8);
}

export function putVar(w: ChunkWriter, value: int64): void {
	let v: uint64 = ((value << 1) ^ (value >> 63)) as uint64;
	while (v >= 128) {
		putByte(w, ((v & 127) | 128) as int32);
		v = v >> 7;
	}
	putByte(w, v as int32);
}

function putFloat(w: ChunkWriter, value: float64): void {
	const scratch = Buffer.alloc(8);
	scratch.writeDoubleLE(value, 0);
	for (let i = 0; i < 8; i += 1) putByte(w, scratch.byteAt(i));
}

export function putText(w: ChunkWriter, text: string): void {
	putVar(w, text.byteLength as int64);
	for (let i = 0; i < text.byteLength; i += 1) putByte(w, text.byteAt(i) as int32);
}

function putBool(w: ChunkWriter, b: boolean): void {
	putByte(w, b ? 1 : 0);
}

function putValue(w: ChunkWriter, c: RaiserConst): void {
	if (typeof c == "string") {
		putByte(w, RaiserValueKind.String as int32);
		putText(w, c);
		return;
	}
	putByte(w, c.kind as int32);
	match (c.kind) {
		RaiserValueKind.Nil => {},
		RaiserValueKind.Int | RaiserValueKind.Bool => putVar(w, c.intVal),
		RaiserValueKind.Float => putFloat(w, c.floatVal),
		_ => { throw new Error(`internal: a chunk constant of value kind ${c.kind as int32}`); },
	};
}

function putRef(w: ChunkWriter, r: RaiserChunkImport): void {
	putByte(w, r.kind as int32);
	putText(w, r.module);
	putText(w, r.symbol);
	putText(w, r.key);
}

function putCopyPlan(w: ChunkWriter, p: RaiserCopyPlan): void {
	putByte(w, p.kind as int32);
	putVar(w, p.names.length as int64);
	for (const n of p.names) putText(w, n);
	putVar(w, p.children.length as int64);
	for (const c of p.children) putVar(w, c as int64);
	putVar(w, p.discriminants.length as int64);
	for (const d of p.discriminants) putVar(w, d);
}

function putClassType(w: ChunkWriter, t: RaiserClassType): void {
	putText(w, t.name);
	putVar(w, t.depth as int64);
	putVar(w, t.display.length as int64);
	for (const id of t.display) putVar(w, id);
	putVar(w, t.fields.length as int64);
	for (let i = 0; i < t.fields.length; i += 1) {
		putText(w, t.fields[i]);
		putByte(w, t.kinds[i] as int32);
		putBool(w, i < t.cyclic.length && t.cyclic[i]);
		putBool(w, i < t.uncounted.length && t.uncounted[i]);
		putVar(w, t.placement.offsets[i] as int64);
		putByte(w, t.placement.mems[i] as int32);
		putVar(w, (t.placement.maybePresent[i] + 1) as int64);
		putVar(w, t.placement.extents[i] as int64);
		putByte(w, t.maybeValues[i] as int32);
	}
	putVar(w, t.placement.held.length as int64);
	for (const at of t.placement.held) putVar(w, at as int64);
	putVar(w, t.placement.size as int64);
	putVar(w, t.destroyFn as int64);
	putBool(w, t.ownedCycle);
	putBool(w, t.dropRunsHook);
}

function putFunction(w: ChunkWriter, fn: RaiserChunkFunction): void {
	const f = fn.source;
	putText(w, f.name);
	putText(w, fn.copyKey);
	putVar(w, f.arity as int64);
	putVar(w, f.regCount as int64);
	for (const c of f.classes) putByte(w, c as int32);
	const shape = f.callShape;
	putBool(w, shape != null);
	if (shape != null) {
		putVar(w, shape!.params.length as int64);
		for (const p of shape!.params) {
			putVar(w, p.words as int64);
			putBool(w, p.block);
		}
		putVar(w, shape!.result.words as int64);
		putBool(w, shape!.result.block);
	}
	putVar(w, f.inlineSites.length as int64);
	for (const site of f.inlineSites) {
		putText(w, site.name);
		putVar(w, site.parent as int64);
		putVar(w, site.callLine as int64);
	}
	putVar(w, f.code.length as int64);
	for (const inst of f.code) {
		putByte(w, inst.op as int32);
		putVar(w, inst.a as int64);
		putVar(w, inst.b as int64);
		putVar(w, inst.c as int64);
		putVar(w, inst.line as int64);
		putVar(w, inst.slot as int64);
		putVar(w, inst.place as int64);
		putVar(w, inst.site as int64);
	}
	putVar(w, f.constants.length as int64);
	for (const c of f.constants) putValue(w, c);
	putVar(w, f.routineRefs.length as int64);
	for (const r of f.routineRefs) putVar(w, r as int64);
	putVar(w, f.copyPlans.length as int64);
	for (const p of f.copyPlans) putCopyPlan(w, p);
	putVar(w, f.classTypes.length as int64);
	for (const t of f.classTypes) putClassType(w, t);
	putVar(w, f.hostSignatures.length as int64);
	for (const text of f.hostSignatures) putText(w, text);
}

export function encodeRaiserChunk(chunk: RaiserChunk): uint8[] {
	const w = new ChunkWriter();
	putText(w, CHUNK_MAGIC);
	putText(w, chunk.id);
	putBool(w, chunk.library);
	putVar(w, chunk.init as int64);
	putVar(w, chunk.deinit as int64);
	putVar(w, chunk.classes.length as int64);
	for (const k of chunk.classes) putText(w, k);
	putVar(w, chunk.imports.length as int64);
	for (const r of chunk.imports) putRef(w, r);
	putVar(w, chunk.globalImports.length as int64);
	for (const r of chunk.globalImports) putRef(w, r);
	putVar(w, chunk.globals.length as int64);
	for (const g of chunk.globals) {
		putValue(w, g.init);
		putText(w, g.copyKey);
		putText(w, g.symbol);
		putText(w, g.key);
	}
	putVar(w, chunk.exports.length as int64);
	for (const e of chunk.exports) {
		putByte(w, e.kind as int32);
		putText(w, e.module);
		putText(w, e.symbol);
		putText(w, e.key);
		putVar(w, e.local as int64);
	}
	putVar(w, chunk.functions.length as int64);
	for (const fn of chunk.functions) putFunction(w, fn);
	putVar(w, chunk.layouts.length as int64);
	for (const l of chunk.layouts) {
		putText(w, l.name);
		putText(w, l.key);
	}
	putVar(w, chunk.beforeReload.length as int64);
	for (const at of chunk.beforeReload) putVar(w, at as int64);
	putVar(w, chunk.afterReload.length as int64);
	for (const at of chunk.afterReload) putVar(w, at as int64);
	return w.bytes;
}

export function encodeRaiserProgram(set: RaiserChunkSet): uint8[] {
	const w = new ChunkWriter();
	for (const b of encodeRaiserChunk(set.program)) w.bytes.push(b);
	for (const b of encodeProgramPart(set)) w.bytes.push(b);
	return w.bytes;
}

export function encodeProgramPart(set: RaiserChunkSet): uint8[] {
	const w = new ChunkWriter();
	putVar(w, set.entry as int64);
	putVar(w, set.records.length as int64);
	for (const r of set.records) {
		putText(w, r.name);
		putVar(w, r.init as int64);
		putVar(w, r.requested.length as int64);
		for (const q of r.requested) putVar(w, q as int64);
		putBool(w, r.hasTLA);
	}
	putVar(w, set.exports.length as int64);
	for (const e of set.exports) {
		putText(w, e.name);
		putVar(w, e.funcIdx as int64);
		putVar(w, e.arity as int64);
		putVar(w, e.sinks.length as int64);
		for (const s of e.sinks) putBool(w, s);
		putVar(w, e.global as int64);
	}
	return w.bytes;
}


// --- Reading ---

// Reads canonical chunk bytes; every malformed byte stops it with the section and offset it was found at.
export class ChunkReader {
	bytes: uint8[];
	at: int32;
	end: int32;
	section: string = "header";

	constructor(bytes: uint8[], at: int32, end: int32) {
		this.bytes = bytes;
		this.at = at;
		this.end = end;
	}
}

export function readFailure(r: ChunkReader, what: string): Error {
	return new Error(`${r.section} at byte ${r.at}: ${what}`);
}

export function getByte(r: ChunkReader): int32 {
	if (r.at >= r.end) throw readFailure(r, "the bytes end inside it");
	const b = r.bytes[r.at] as int32;
	r.at += 1;
	return b;
}

export function getVar(r: ChunkReader): int64 {
	let raw: uint64 = 0;
	let shift: uint64 = 0;
	for (let i = 0; i < 10; i += 1) {
		const b = getByte(r);
		if (i == 9 && b > 1) throw readFailure(r, "a number wider than 64 bits");
		raw = raw | (((b & 127) as uint64) << shift);
		if (b < 128) {
			if (b == 0 && i > 0) throw readFailure(r, "a number not written in its shortest form");
			return ((raw >> 1) as int64) ^ -((raw & 1) as int64);
		}
		shift += 7;
	}
	throw readFailure(r, "a number longer than ten bytes");
}

export function getInt(r: ChunkReader, min: int64, max: int64, what: string): int32 {
	const v = getVar(r);
	if (v < min || v > max) throw readFailure(r, `${what} ${v} outside ${min}..${max}`);
	return v as int32;
}

// A count is at most the bytes left, since every element takes at least one byte.
export function getCount(r: ChunkReader, what: string): int32 {
	return getInt(r, 0, (r.end - r.at) as int64, what);
}

// An enum written as one byte.
function getTag(r: ChunkReader, max: int32, what: string): int32 {
	const b = getByte(r);
	if (b > max) throw readFailure(r, `${what} ${b} outside 0..${max}`);
	return b;
}

export function getBool(r: ChunkReader): boolean {
	const b = getByte(r);
	if (b > 1) throw readFailure(r, `a flag byte ${b}`);
	return b == 1;
}

// A string constant's bytes: a program's strings hold encoded lone surrogates too, so it is well-formed generalized UTF-8.
function getStringValue(r: ChunkReader): string {
	const n = getCount(r, "a string length");
	const start = r.at;
	r.at += n;
	const view = r.bytes[start .. start + n];
	if (wellFormedPrefix(view, 0, true) != n as int64) throw readFailure(r, "a string that is not well-formed UTF-8");
	return utf8String(view, true);
}

export function getText(r: ChunkReader): string {
	const n = getCount(r, "a text length");
	const start = r.at;
	r.at += n;
	const view = r.bytes[start .. start + n];
	if (wellFormedPrefix(view, 0, false) != n as int64) throw readFailure(r, "text that is not well-formed UTF-8");
	return decodeUtf8(view);
}

function getFloat(r: ChunkReader): float64 {
	if (r.end - r.at < 8) throw readFailure(r, "the bytes end inside a float");
	const scratch = Buffer.alloc(8);
	for (let i = 0; i < 8; i += 1) scratch.writeUInt8(r.bytes[r.at + i] as number, i);
	r.at += 8;
	return scratch.readDoubleLE(0);
}

const INT32_MIN: int64 = -2147483648;
const INT32_MAX: int64 = 2147483647;

function getValue(r: ChunkReader): RaiserConst {
	const kind = getByte(r);
	if (kind == RaiserValueKind.Nil as int32) return raiserNil();
	if (kind == RaiserValueKind.Bool as int32) return raiserBool(getInt(r, 0, 1, "a boolean") == 1);
	if (kind == RaiserValueKind.Int as int32) return raiserInt(getVar(r));
	if (kind == RaiserValueKind.Float as int32) return raiserFloat(getFloat(r));
	if (kind == RaiserValueKind.String as int32) return getStringValue(r);
	throw readFailure(r, `a constant of value kind ${kind}`);
}

function getGlobalInit(r: ChunkReader): RaiserValue {
	const init = getValue(r);
	if (typeof init == "string") throw readFailure(r, "a global that starts as a string constant");
	return init;
}

function getRef(r: ChunkReader): RaiserChunkImport {
	const kind = getTag(r, RaiserChunkRef.Deinit as int32, "a reference kind");
	return { kind: kind as RaiserChunkRef, module: getText(r), symbol: getText(r), key: getText(r) };
}

function getRegClass(r: ChunkReader): RaiserRegClass {
	return getTag(r, RaiserRegClass.Bool as int32, "a register class") as RaiserRegClass;
}

function getCopyPlan(r: ChunkReader): RaiserCopyPlan {
	const kind = getTag(r, RaiserCopyKind.Tuple as int32, "a copy plan kind") as RaiserCopyKind;
	const names: string[] = [];
	for (let n = getCount(r, "a name count"); n > 0; n -= 1) names.push(getText(r));
	const children: int32[] = [];
	for (let n = getCount(r, "a child count"); n > 0; n -= 1) children.push(getInt(r, -1, INT32_MAX, "a child plan"));
	const discriminants: int64[] = [];
	for (let n = getCount(r, "a discriminant count"); n > 0; n -= 1) discriminants.push(getVar(r));
	return { kind, names, children, discriminants, laid: null, laidChildren: [] };
}

function getClassType(r: ChunkReader): RaiserClassType {
	const name = getText(r);
	const depth = getInt(r, -1, 63, "a class depth");
	const display: int64[] = [];
	for (let n = getCount(r, "a display length"); n > 0; n -= 1) display.push(getVar(r));
	const fields: string[] = [];
	const kinds: RaiserRegClass[] = [];
	const cyclic: boolean[] = [];
	const uncounted: boolean[] = [];
	const offsets: int32[] = [];
	const mems: MemKind[] = [];
	const maybePresent: int32[] = [];
	const extents: int32[] = [];
	const maybeValues: RaiserRegClass[] = [];
	for (let n = getCount(r, "a field count"); n > 0; n -= 1) {
		fields.push(getText(r));
		kinds.push(getRegClass(r));
		cyclic.push(getBool(r));
		uncounted.push(getBool(r));
		offsets.push(getInt(r, 0, INT32_MAX, "a field offset"));
		mems.push(getTag(r, MemKind.Ptr as int32, "a field memory kind") as MemKind);
		maybePresent.push(getInt(r, 0, INT32_MAX, "a field's present byte offset") - 1);
		extents.push(getInt(r, 0, INT32_MAX, "a field's inline extent"));
		maybeValues.push(getRegClass(r));
	}
	const held: int32[] = [];
	for (let n = getCount(r, "a held string count"); n > 0; n -= 1) held.push(getInt(r, 0, INT32_MAX, "a held string offset"));
	const size = getInt(r, 0, INT32_MAX, "a cell size");
	const destroyFn = getInt(r, -1, INT32_MAX, "a destroy routine");
	const ownedCycle = getBool(r);
	const dropRunsHook = getBool(r);
	return { name, depth, display, fields, fieldIds: [], kinds, maybeValues, zeroSlots: [], zeroWordSlots: 0, zeroRefSlots: 0, dynCount: 0, cyclic, uncounted, destroyFn, ownedCycle, dropRunsHook, tableIndex: -1, placement: { offsets, mems, maybePresent, extents, held, size }, parts: [] };
}

function getShape(r: ChunkReader): RaiserSlotShape {
	return { words: getInt(r, 0, 65535, "a slot width") as number, block: getBool(r) };
}

function getFunction(r: ChunkReader): RaiserChunkFunction {
	const name = getText(r);
	const copyKey = getText(r);
	const arity = getInt(r, 0, 255, "an arity");
	const regCount = getCount(r, "a register count");
	const classes: RaiserRegClass[] = [];
	for (let i = 0; i < regCount; i += 1) classes.push(getRegClass(r));
	let callShape: RaiserCallShape | null = null;
	if (getBool(r)) {
		const params: RaiserSlotShape[] = [];
		for (let n = getCount(r, "a parameter count"); n > 0; n -= 1) params.push(getShape(r));
		callShape = { params, result: getShape(r) };
	}
	const inlineSites: RaiserInlineSite[] = [];
	for (let n = getCount(r, "an inline site count"); n > 0; n -= 1) {
		inlineSites.push({ name: getText(r), parent: getInt(r, 0, INT32_MAX, "an inline parent"), callLine: getInt(r, 0, INT32_MAX, "a call line") });
	}
	const code: RaiserInstruction[] = [];
	for (let n = getCount(r, "an instruction count"); n > 0; n -= 1) {
		const op = getTag(r, LAST_RAISER_OPCODE as int32, "an opcode") as RaiserOpcode;
		const inst = raiserABC(op, getInt(r, INT32_MIN, INT32_MAX, "operand a"), getInt(r, INT32_MIN, INT32_MAX, "operand b"), getInt(r, INT32_MIN, INT32_MAX, "operand c"));
		inst.line = getInt(r, 0, INT32_MAX, "a line");
		inst.slot = getInt(r, INT32_MIN, INT32_MAX, "a slot");
		inst.place = getInt(r, 0, 65535, "a field placement");
		inst.site = getInt(r, 0, INT32_MAX, "an inline site");
		code.push(inst);
	}
	const constants: RaiserConst[] = [];
	for (let n = getCount(r, "a constant count"); n > 0; n -= 1) constants.push(getValue(r));
	const routineRefs: int32[] = [];
	for (let n = getCount(r, "a routine reference count"); n > 0; n -= 1) routineRefs.push(getInt(r, 0, INT32_MAX, "a routine reference"));
	const copyPlans: RaiserCopyPlan[] = [];
	for (let n = getCount(r, "a copy plan count"); n > 0; n -= 1) copyPlans.push(getCopyPlan(r));
	const classTypes: RaiserClassType[] = [];
	for (let n = getCount(r, "a class type count"); n > 0; n -= 1) classTypes.push(getClassType(r));
	const hostSignatures: string[] = [];
	for (let n = getCount(r, "a host signature count"); n > 0; n -= 1) hostSignatures.push(getText(r));
	if (hostSignatures.length % 2 != 0) throw readFailure(r, "a host routine without its signature");
	return { source: { name, code, constants, arity, regCount, classes, inlineSites, callShape, copyPlans, classTypes, routineRefs, hostSignatures }, copyKey };
}

export function readChunk(r: ChunkReader): RaiserChunk {
	if (getText(r) != CHUNK_MAGIC) throw readFailure(r, `no ${CHUNK_MAGIC} chunk`);
	const id = getText(r);
	const library = getBool(r);
	const init = getInt(r, -1, INT32_MAX, "an init routine");
	const deinit = getInt(r, -1, INT32_MAX, "a deinit routine");
	const classes: string[] = [];
	for (let n = getCount(r, "a class count"); n > 0; n -= 1) classes.push(getText(r));
	const imports: RaiserChunkImport[] = [];
	for (let n = getCount(r, "an import count"); n > 0; n -= 1) imports.push(getRef(r));
	const globalImports: RaiserChunkImport[] = [];
	for (let n = getCount(r, "a global import count"); n > 0; n -= 1) globalImports.push(getRef(r));
	const globals: RaiserChunkGlobal[] = [];
	for (let n = getCount(r, "a global count"); n > 0; n -= 1) {
		const global: RaiserChunkGlobal = { init: getGlobalInit(r), copyKey: getText(r), symbol: getText(r), key: getText(r) };
		if (global.copyKey == "" && global.symbol == "") throw readFailure(r, "an owned global without its name");
		globals.push(global);
	}
	const exports: RaiserChunkExport[] = [];
	for (let n = getCount(r, "an export count"); n > 0; n -= 1) {
		const ref = getRef(r);
		exports.push({ kind: ref.kind, module: ref.module, symbol: ref.symbol, key: ref.key, local: getInt(r, 0, INT32_MAX, "an export slot") });
	}
	const functions: RaiserChunkFunction[] = [];
	for (let n = getCount(r, "a function count"); n > 0; n -= 1) functions.push(getFunction(r));
	const layouts: RaiserChunkLayout[] = [];
	for (let n = getCount(r, "a layout count"); n > 0; n -= 1) layouts.push({ name: getText(r), key: getText(r) });
	const beforeReload: int32[] = [];
	for (let n = getCount(r, "a before-reload count"); n > 0; n -= 1) beforeReload.push(getInt(r, 0, (functions.length - 1) as int64, "a before-reload routine"));
	const afterReload: int32[] = [];
	for (let n = getCount(r, "an after-reload count"); n > 0; n -= 1) afterReload.push(getInt(r, 0, (functions.length - 1) as int64, "an after-reload routine"));
	return { id, library, functions, imports, globals, globalImports, classes, exports, init, deinit, layouts, beforeReload, afterReload };
}

export interface RaiserProgramPart {
	entry: int32;
	records: RaiserProgramRecord[];
	exports: RaiserExport[];
}

export function readProgramPart(r: ChunkReader): RaiserProgramPart {
	const entry = getInt(r, 0, INT32_MAX, "the entry routine");
	const records: RaiserProgramRecord[] = [];
	for (let n = getCount(r, "a record count"); n > 0; n -= 1) {
		const name = getText(r);
		const init = getInt(r, -1, INT32_MAX, "a record init");
		const requested: int32[] = [];
		for (let k = getCount(r, "a requested count"); k > 0; k -= 1) requested.push(getInt(r, 0, INT32_MAX, "a requested record"));
		records.push({ name, init, requested, hasTLA: getBool(r) });
	}
	const exports: RaiserExport[] = [];
	for (let n = getCount(r, "an export count"); n > 0; n -= 1) {
		const name = getText(r);
		const funcIdx = getInt(r, -1, INT32_MAX, "an export routine");
		const arity = getInt(r, 0, 255, "an export arity");
		const sinks: boolean[] = [];
		for (let k = getCount(r, "a sink count"); k > 0; k -= 1) sinks.push(getBool(r));
		exports.push({ name, funcIdx, arity, sinks, global: getInt(r, -1, INT32_MAX, "an export global") });
	}
	return { entry, records, exports };
}

test "a chunk keeps the extent and the string handles of an inline field and refuses a chunk of the previous format by name" {
	const t = createClassType("Holder", -1, [], ["a", "p"], [RaiserRegClass.Word, RaiserRegClass.Word]);
	setClassPlacement(t, { offsets: [0, 8], mems: [MemKind.I64, MemKind.Block], maybePresent: [-1, -1], extents: [0, 24], held: [8, 16], size: 32 }, [RaiserRegClass.Dyn, RaiserRegClass.Dyn]);
	const w = new ChunkWriter();
	putClassType(w, t);
	const back = getClassType(new ChunkReader(w.bytes, 0, w.bytes.length as int32));
	assert back.placement.extents[0] == 0 && back.placement.extents[1] == 24 && back.placement.offsets[1] == 8 && back.placement.mems[1] == MemKind.Block;
	assert back.placement.held.length == 2 && back.placement.held[0] == 8 && back.placement.held[1] == 16;
	const old = new ChunkWriter();
	putText(old, "RCK11");
	let message = "";
	try {
		readChunk(new ChunkReader(old.bytes, 0, old.bytes.length as int32));
	} catch (e) {
		message = (e as Error).message;
	}
	assert message.includes("no RCK12 chunk"), message;
}
