import { env } from "std/process";
import { Node, Symbol, Type, InlineFrame } from "../../ast/node";
import { CheckerContext } from "../../checker/context";
import { identName, getIdentId } from "../../checker/idents";
import { wellKnownTypes } from "../../checker/types";
import { escapeP, startRow, closeOver, emitObjectRows, readObjectRow, linkTypesAndSymbols, linkNodes, HomeTable, DefinedNames, ownedSymCount, definedNames, homeDefined } from "../../checker/rowCodec";
import {
	UnitOut, UnitIn,
	begin, end, putInt, putText, putIntList, putNode,
	row, close, getI32, getCount, getText, getIntList, getNode,
} from "../../checker/stdUnit";
import { flowStart, flowStop, flowTally } from "../flows";

const LOWERED_MAGIC = "MSLW1";

export function loweredRoundTripOn(): boolean {
	return env.get("MSC_LOWER_ROUNDTRIP") == "1";
}

export class LoweredHomes {
	homes: HomeTable = new HomeTable();
	symClaims: HashMap<Symbol, string> = new HashMap<Symbol, string>();
	typeClaims: HashMap<Type, string> = new HashMap<Type, string>();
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

export class LoweredEncoded {
	text: string = "";
	claimedSyms: int32[] = [];
	claimedTypes: int32[] = [];
}

function collectFrames(frames: InlineFrame[], at: HashMap<InlineFrame, int32>, f: InlineFrame | null): void {
	if (f == null || at.has(f)) return;
	collectFrames(frames, at, f.parent);
	at.set(f, frames.length as int32);
	frames.push(f);
}

export function encodeLowered(modPath: string, tree: Node, ctx: CheckerContext, reg: LoweredHomes): string {
	const o = new UnitOut();
	const w = o.w;
	w.ownPath = modPath;
	w.lowered = true;
	w.symClaims = reg.symClaims;
	w.typeClaims = reg.typeClaims;
	w.enqNode(tree);
	w.closeOver();
	const frames: InlineFrame[] = [];
	for (const n of w.nodes) collectFrames(frames, w.frameIdx, n.inlineFrame);
	const cache = ctx.table.identCache;
	const owned = w.ownedSymCount();
	const nameTexts: string[] = [];
	for (let i = 0; i < owned; i += 1) nameTexts.push(w.syms[i].nameId > 0 ? identName(cache, w.syms[i].nameId) : "");
	const names = w.definedNames();
	const clash = reg.homes.homeDefined(names, w.syms, w.types);
	if (clash != "") throw new Error(`internal: lowered tree of ${modPath} defines ${clash}, which another module of this build already defines`);
	const definedSyms = new HashSet<int32>();
	const definedTypes = new HashSet<int32>();
	for (let i = 0; i < names.keys.length; i += 1) {
		definedSyms.add(names.syms[i]);
		if (names.ownTypes[i] >= 0) definedTypes.add(names.ownTypes[i]);
		if (names.nominalTypes[i] >= 0) definedTypes.add(names.nominalTypes[i]);
	}
	o.emitting = true;
	o.lines = [LOWERED_MAGIC, `K\t${escapeP(modPath)}`];
	for (let i = 0; i < frames.length; i += 1) {
		const f = frames[i];
		o.lines.push(`F\t${i}\t${escapeP(f.name)}\t${f.parent == null ? -1 : w.frameIdx.get(f.parent!)!}\t${f.callLine}`);
	}
	w.emitObjectRows(o.lines);
	let namedTypes = 0;
	for (const line of o.lines) if (line.startsWith("L\t")) namedTypes += 1;
	const wellKnown = new HashSet<Type>();
	for (const t of wellKnownTypes()) wellKnown.add(t);
	const out = new LoweredEncoded();
	for (let i = 0; i < owned; i += 1) if (!definedSyms.has(i as int32)) out.claimedSyms.push(i as int32);
	const ownedTypes = w.types.length - namedTypes;
	for (let i = 0; i < ownedTypes; i += 1) if (!definedTypes.has(i as int32) && !wellKnown.has(w.types[i])) out.claimedTypes.push(i as int32);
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
	o.end();
	o.begin("p");
	o.putNode(tree);
	o.end();
	o.begin(".");
	o.end();
	if (o.problem != "") throw new Error(`internal: lowered tree of ${modPath} cannot be written: ${o.problem}`);
	for (const i of out.claimedSyms) {
		const name = `@${modPath}#${i}`;
		reg.symClaims.set(w.syms[i], name);
		if (!reg.homes.homeSym(name, w.syms[i])) throw new Error(`internal: lowered tree of ${modPath} claims ${name} twice`);
	}
	for (const i of out.claimedTypes) {
		const name = `@${modPath}#t${i}`;
		reg.typeClaims.set(w.types[i], name);
		if (!reg.homes.homeType(name, w.types[i])) throw new Error(`internal: lowered tree of ${modPath} claims ${name} twice`);
	}
	reg.nodes += w.nodes.length;
	reg.syms += w.syms.length;
	reg.types += w.types.length;
	return o.lines.join("\n");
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
	if (a.headerPath != b.headerPath) return "headerPath";
	if (a.jsModulePath != b.jsModulePath) return "jsModulePath";
	if (a.overloadIdx != b.overloadIdx) return "overloadIdx";
	if (a.disamb != b.disamb) return "disamb";
	if (a.itemModule != b.itemModule) return "itemModule";
	if (a.item != b.item) return "item";
	if (a.builtinKind != b.builtinKind) return "builtinKind";
	return "";
}

function sameType(a: Type, b: Type): string {
	if (a.kind != b.kind) return "kind";
	if (a.typeName != b.typeName) return "typeName";
	if (a.typeValue != b.typeValue) return "typeValue";
	if (a.callConv != b.callConv) return "callConv";
	return "";
}

function missingNames(modPath: string, u: UnitIn, reg: LoweredHomes): void {
	const missing: string[] = [];
	for (const name of u.objs.typeNames) if (!reg.homes.typesByName.has(name)) missing.push(name);
	for (const name of u.objs.symNames) if (!reg.homes.symsByName.has(name)) missing.push(name);
	if (missing.length == 0) return;
	const more = missing.length > 1 ? ` (and ${missing.length - 1} more, first of them ${missing.length > 2 ? missing[1] : ""})` : "";
	throw new Error(`internal: lowered tree of ${modPath} names ${missing[0]}, which no module of this build defines${more}`);
}

export function decodeLowered(text: string, modPath: string, ctx: CheckerContext, reg: LoweredHomes): Node {
	const u = new UnitIn(text);
	const header = `${LOWERED_MAGIC}\nK\t${escapeP(modPath)}`;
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
	if (u.problem == "" && u.row("c")) {
		claimedSyms = u.getIntList();
		claimedTypes = u.getIntList();
		u.close();
	}
	let root: Node | null = null;
	if (u.problem == "" && u.row("p")) {
		root = u.getNode();
		u.close();
	}
	if (u.problem != "" || root == null) throw new Error(`internal: lowered tree of ${modPath} cannot be read: ${u.problem != "" ? u.problem : "no root"}`);
	if (nameTexts.length > syms.length) throw new Error(`internal: lowered tree of ${modPath} names ${nameTexts.length} symbols of ${syms.length}`);
	missingNames(modPath, u, reg);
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
	for (const i of claimedSyms) {
		const name = `@${modPath}#${i}`;
		const live = reg.homes.symsByName.get(name);
		if (live == null || i < 0 || i >= syms.length) throw new Error(`internal: lowered tree of ${modPath} claims ${name}, which no module of this build holds`);
		const moved = sameSymbol(syms[i], live);
		if (moved != "") throw new Error(`internal: lowered tree of ${modPath} reads ${name} (${live.name}) back with another ${moved}`);
		if (movedSymbol(syms[i], live)) reg.movedSyms += 1;
		syms[i] = live;
		adopted.add(i);
		u.objs.keptSym.add(i);
	}
	for (const i of claimedTypes) {
		const name = `@${modPath}#t${i}`;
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
