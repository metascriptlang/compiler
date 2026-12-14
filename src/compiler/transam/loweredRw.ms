import { Node, NodeKind, Symbol } from "../../ast/node";
import { Visit, anyDescendant } from "../../ast/visitor";
import { CheckerContext } from "../../checker/context";
import { invokedMacroSym } from "../../checker/callResolve";
import { hasModuleFlag } from "../../transform/lowering/moduleTdz";
import {
	LoweredHomes, LoweredGuard, LoweredPub, LoweredSnap, LoadedLowered, OpenUnit, UnitProbe, claimedIdentityNow,
	snapMoved, noteMinter, unitOwners, probeStageT, openStageT, stageTPub, stageTStub, writeStageT, encodeLowered, unitModuleKey, loweredSourceDigest, loweredReadRows, nodesRestarted,
} from "./lowered";

import { answerProgramReads, answerConstVerdictReads, programReadNow, SUBCLASSES_READ, HELD_READ, CONST_VERDICT_READ, PROGRAM_READ_KINDS } from "./lowerReads";
import { subclassFactNow, heldFactNow } from "../../transform/cycles";
import { flowStart, flowStop } from "../flows";

// Partial hits before analysis (MSC_LOWER_UNITS_MODE=rw): a module whose unit is valid is loaded in place of its transform head and tail.

export class RwState {
	dir: string = "";
	config: string = "";
	compiler: string = "";
	reg: LoweredHomes = new LoweredHomes();
	position: HashMap<string, int32> = new HashMap<string, int32>();
	keys: HashMap<string, string> = new HashMap<string, string>();
	unkeyed: HashMap<string, string> = new HashMap<string, string>();
	valid: HashMap<string, boolean> = new HashMap<string, boolean>();
	why: HashMap<string, string> = new HashMap<string, string>();
	probes: HashMap<string, UnitProbe> = new HashMap<string, UnitProbe>();
	units: HashMap<string, string> = new HashMap<string, string>();
	snaps: HashMap<string, LoweredSnap> = new HashMap<string, LoweredSnap>();
	stubs: HashMap<string, string> = new HashMap<string, string>();
	reasons: HashMap<string, int32> = new HashMap<string, int32>();
	listing: string[] = [];
	loaded: int32 = 0;
	transformed: int32 = 0;
	written: int32 = 0;
	loadMs: number = 0;
	encodeMs: number = 0;
	writeMs: number = 0;
}

export function rwOpen(dir: string, config: string, compiler: string): RwState {
	const rw = new RwState();
	rw.dir = dir;
	rw.config = config;
	rw.compiler = compiler;
	return rw;
}

export function rwCount(rw: RwState, reason: string): void {
	rw.reasons.set(reason, (rw.reasons.get(reason) ?? 0) + 1);
}

// What a module's unit depends on from the modules it imports: their interface digests, in the order the modules are lowered. Reads of an import's lowered facts (inlined bodies, shared hooks) are recorded in the unit and asked again when the module's head turn comes.
export function unitKeyText(modPath: string, order: string[], fps: HashMap<string, string>, ifs: HashMap<string, string>, closure: HashSet<string>): string {
	const rows: string[] = [];
	for (const path of order) {
		if (path == modPath) rows.push(`${unitModuleKey(path)}\t${fps.get(path) ?? "?"}`);
		else if (closure.has(path)) rows.push(`${unitModuleKey(path)}\t${ifs.get(path) ?? "?"}`);
	}
	return rows.join("\n");
}

// One key per module over its own source, checked tree, routed instances and async plan, and the interface of each module it imports.
export function rwPlan(rw: RwState, order: string[], fps: HashMap<string, string>, ifs: HashMap<string, string>, closures: HashMap<string, HashSet<string>>): void {
	for (let i = 0; i < order.length; i += 1) rw.position.set(order[i], i as int32);
	for (const modPath of order) {
		const unkeyed = (fps.get(modPath) ?? "?").includes("unkeyed");
		rw.keys.set(modPath, unkeyed ? "" : loweredSourceDigest(unitKeyText(modPath, order, fps, ifs, closures.get(modPath)!)));
		rw.unkeyed.set(modPath, unkeyed ? `instances routed to ${modPath} have no content key` : "");
	}
}

export function rwGuard(rw: RwState, modPath: string, rawSource: string): LoweredGuard {
	const guard = new LoweredGuard();
	guard.source = loweredSourceDigest(rawSource);
	guard.config = rw.config;
	guard.compiler = rw.compiler;
	guard.key = rw.keys.get(modPath) ?? "";
	return guard;
}

export function rwSensitive(tree: Node, ctx: CheckerContext): string {
	let kind = "";
	anyDescendant(tree, (n: Node): Visit => {
		if (n.kind == NodeKind.MacroInvocation && invokedMacroSym(ctx, n) != null) kind = "invokes a macro";
		else if (n.kind == NodeKind.ComptimeBlock) kind = "has a comptime block";
		return kind == "" ? Visit.Descend : Visit.Hit;
	});
	return kind;
}

export class RwCapture {
	pub: LoweredPub = new LoweredPub();
	sensitive: string = "";
	census: int32[] = [];
	flagMark: int32 = 0;
	duMark: int32 = 0;
	textMark: int32 = 0;
	asyncAt: int32 = 0;
	moved: string[] = [];
}

export class RwVerdict {
	loaded: boolean = false;
	reason: string = "";
	detail: string = "";
	open: OpenUnit | null = null;
	pub: LoadedLowered | null = null;
	reads: string[][] = [];
}

// Before any head runs: whether each module's key and the recorded reads that can be asked now still hold. The reads of what an import lowered are asked at the module's head turn.
export function rwProbeAll(rw: RwState, order: string[], raws: HashMap<string, string>, asyncBodies: HashSet<string>, closures: HashMap<string, HashSet<string>>, overridesNow: (key: string) => string | null, ctorBound: HashMap<string, string>, verdicts: HashMap<string, string>, lazyNodes: boolean = false): void {
	const t0 = performance.now();
	const symOf = (name: string): Symbol | null => rw.reg.homes.symsByName.get(name) ?? null;
	answerProgramReads(SUBCLASSES_READ, (key: string): string | null => subclassFactNow(key, symOf));
	answerProgramReads(HELD_READ, (key: string): string | null => heldFactNow(key, symOf));
	answerConstVerdictReads(verdicts);
	const own = new HashMap<string, boolean>();
	for (const modPath of order) {
		const key = rw.keys.get(modPath) ?? "";
		own.set(modPath, false);
		if (key == "") {
			rw.why.set(modPath, rw.unkeyed.get(modPath) ?? "unkeyed");
			continue;
		}
		const probe = probeStageT(rw.dir, modPath, rwGuard(rw, modPath, raws.get(modPath)!), lazyNodes);
		if (probe.reason != "") {
			rw.why.set(modPath, probe.reason == "no unit" ? "no unit for the key of its closure" : `${probe.reason} changed`);
			continue;
		}
		let why = "";
		for (const r of probe.reads) {
			if (r[0] == "asyncBody") {
				if (r[2] != (asyncBodies.has(modPath) ? "1" : "0")) why = "async plan changed";
			} else if (r[0] == "overrides") {
				const now = overridesNow(r[1]);
				if (now == null || now != r[2]) why = "overrides changed";
			} else if (r[0] == "ctorBound") {
				if (r[2] != (ctorBound.get(modPath) ?? "")) why = "constructor bindings changed";
			} else if (r[0] == CONST_VERDICT_READ) {
				if (r[2] != (verdicts.get(r[1]) ?? "0")) why = "a const verdict changed";
			} else if (r[0] == "iterOffer" || r[0] == "iterOffersAny" || r[0] == "hookOp" || PROGRAM_READ_KINDS.includes(r[0])) {
				continue;
			} else throw new Error(`internal: lowered unit of ${modPath} records a read of kind '${r[0]}' that nothing can ask again`);
		}
		if (why != "") {
			rw.why.set(modPath, why);
			continue;
		}
		own.set(modPath, true);
		rw.probes.set(modPath, probe);
	}
	for (const modPath of order) if (own.get(modPath) == true) rw.valid.set(modPath, true);
	rw.loadMs += performance.now() - t0;
}

// At the module's head turn: load its unit in place of its head and tail, or say why not.
export function rwLoad(rw: RwState, modPath: string, ctx: CheckerContext, readNow: (kind: string, key: string) => string, defer: boolean = false): RwVerdict {
	const v = new RwVerdict();
	if (rw.valid.get(modPath) != true) {
		v.reason = rw.why.get(modPath) ?? "not valid";
		return v;
	}

	const probe = rw.probes.get(modPath)!;
	if (probe.refused != "") {
		v.reason = `unit refused: ${probe.refused}`;
		return v;
	}
	const t0 = performance.now();
	const fCheck = flowStart();
	for (const r of probe.reads) {
		if (PROGRAM_READ_KINDS.includes(r[0])) {
			if (programReadNow(r[0], r[1]) != r[2]) {
				v.reason = `a ${r[0]} fact changed`;
				v.detail = r[1];
				return v;
			}
			continue;
		}
		if (r[0] != "iterOffer" && r[0] != "iterOffersAny" && r[0] != "hookOp") continue;
		if (readNow(r[0], r[1]) != r[2]) {
			v.reason = "a fact of an import changed";
			v.detail = `${r[0]} ${r[1]}`;
			return v;
		}
	}
	for (const n of probe.needs) {
		if (!rw.reg.homes.typesByName.has(n)) {
			v.reason = "a type of an import is not defined";
			v.detail = n;
			return v;
		}
	}
	for (const r of probe.refs) {
		for (const item of r[1].split("\u001e")) {
			if (item == "") continue;
			const cut = item.indexOf("\u0001");
			if (cut < 0) throw new Error(`internal: lowered unit of ${modPath} has a malformed claim '${item}' of ${r[0]}`);
			const name = item.substring(0, cut);
			const now = claimedIdentityNow(rw.reg, name);
			if (now != item.substring(cut + 1)) {
				v.reason = "a claimed symbol of an import changed";
				v.detail = `${name} of ${r[0]} wanted '${item.substring(cut + 1)}', now '${now}'`;
				return v;
			}
		}
	}
	flowStop("a.rw.load.check", fCheck);
	const open = openStageT(probe, modPath, ctx, rw.reg, defer);
	const fPub = flowStart();
	const pub = stageTPub(open);
	flowStop("a.rw.load.pub", fPub);
	for (const binding of pub.pub.flagBindings) {
		if (hasModuleFlag(binding)) {
			v.reason = "a module flag was made earlier";
			return v;
		}
	}
	for (const op of pub.pub.ops) noteMinter(rw.reg, op.sym, modPath);
	for (const f of pub.pub.flagSyms) rw.reg.mintedBy.set(f, modPath);
	rw.probes.delete(modPath);
	rw.loadMs += performance.now() - t0;
	v.loaded = true;
	v.reads = probe.reads;
	v.open = open;
	v.pub = pub;
	return v;
}

// Right after the module's tail: the tree and what the head and tail published, or the reason none can be loaded.
export function rwEncode(rw: RwState, modPath: string, rawSource: string, tree: Node, ctx: CheckerContext, pub: LoweredPub, refusal: string): void {
	const guard = rwGuard(rw, modPath, rawSource);
	if (guard.key == "") return;
	pub.reads = loweredReadRows(modPath);
	let why = refusal;
	if (why == "") {
		const t0 = performance.now();
		const snap = new LoweredSnap();
		const text = encodeLowered(modPath, tree, ctx, rw.reg, pub, guard, snap);
		rw.encodeMs += performance.now() - t0;
		if (text == "") why = rw.reg.refusal;
		else {
			rw.units.set(modPath, text);
			rw.snaps.set(modPath, snap);
		}
	}
	if (why != "") {
		rw.listing.push(`lowered unit: not written ${modPath} (${why})`);
		rw.stubs.set(modPath, stageTStub(modPath, guard, pub.reads, why));
		rwCount(rw, `no unit written: ${why.startsWith("names an unclaimed") ? "names an unclaimed symbol of another module" : why}`);
	}
}

// After every tail, so a symbol another module's tail moved since a unit was encoded keeps that unit from being loaded.
export function rwFlush(rw: RwState, byPath: HashMap<string, string>): void {
	const t0 = performance.now();
	const written: string[] = [];
	for (const modPath of rw.units.keys()) written.push(modPath);
	written.sort((a: string, b: string): number => (rw.position.get(a) ?? 0) - (rw.position.get(b) ?? 0));
	const dead = new HashMap<string, string>();
	const stubbed = new HashSet<string>();
	for (const modPath of rw.stubs.keys()) stubbed.add(unitModuleKey(modPath));
	for (const modPath of written) {
		const fMoved = flowStart();
		const moved = snapMoved(rw.snaps.get(modPath)!);
		flowStop("flush.moved", fMoved);
		let why = moved.refusal == "" ? "" : `a symbol or type moved after its tail (${moved.refusal})`;
		if (why == "") {
			for (const owner of unitOwners(rw.units.get(modPath)!)) {
				if (dead.has(owner) || stubbed.has(owner)) why = `it names ${owner}, which has no unit`;
			}
		}
		if (why != "") {
			dead.set(unitModuleKey(modPath), why);
			stubbed.add(unitModuleKey(modPath));
			rwCount(rw, why.startsWith("it names") ? "no unit written: its owner has no unit" : "no unit written: a symbol or type moved after its tail");
			rw.listing.push(`lowered unit: not written ${modPath} (${why})`);
			rw.stubs.set(modPath, stageTStub(modPath, rwGuard(rw, modPath, byPath.get(modPath)!), loweredReadRows(modPath), why));
			continue;
		}
		const text = rw.units.get(modPath)!;
		const fWrite = flowStart();
		writeStageT(rw.dir, modPath, rw.keys.get(modPath)!, moved.rows.length == 0 ? text : `${text}\n${moved.rows.join("\n")}`);
		flowStop("flush.write", fWrite);
		rw.written += 1;
	}
	for (const modPath of rw.stubs.keys()) writeStageT(rw.dir, modPath, rw.keys.get(modPath)!, rw.stubs.get(modPath)!);
	rw.writeMs += performance.now() - t0;
}

export function rwLine(rw: RwState): string {
	const parts: string[] = [];
	for (const reason of rw.reasons.keys()) parts.push(`[${reason}]x${rw.reasons.get(reason)}`);
	parts.sort();
	return `lowered: loaded=${rw.loaded} transformed=${rw.transformed} written=${rw.written} restarted=${nodesRestarted()} ${parts.join(" ")} (load ${Math.round(rw.loadMs)}ms, encode ${Math.round(rw.encodeMs)}ms, write ${Math.round(rw.writeMs)}ms)`;
}
