import { Node, NodeKind } from "../../ast/node";
import { Visit, anyDescendant } from "../../ast/visitor";
import { CheckerContext } from "../../checker/context";
import { invokedMacroSym } from "../../checker/callResolve";
import { hasModuleFlag } from "../../transform/lowering/moduleTdz";
import {
	LoweredHomes, LoweredGuard, LoweredPub, LoweredSnap, LoadedLowered, OpenUnit, UnitProbe,
	snapMoved, SnapMoves, noteMinter, unitOwners, probeStageT, openStageT, stageTPub, stageTStub, writeStageT, encodeLowered, loweredSourceDigest, loweredReadRows,
} from "./lowered";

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

// One key per module over the sources, routed instances and async plan of its import closure, in the order the modules are lowered.
export function rwPlan(rw: RwState, order: string[], fps: HashMap<string, string>, closures: HashMap<string, HashSet<string>>): void {
	for (let i = 0; i < order.length; i += 1) rw.position.set(order[i], i as int32);
	for (const modPath of order) {
		const closure = closures.get(modPath)!;
		const rows: string[] = [];
		let unkeyed = "";
		for (const path of order) {
			if (path != modPath && !closure.has(path)) continue;
			const fp = fps.get(path) ?? "?";
			if (fp.includes("unkeyed")) unkeyed = path;
			rows.push(`${path}\t${fp}`);
		}
		rw.keys.set(modPath, unkeyed == "" ? loweredSourceDigest(rows.join("\n")) : "");
		rw.unkeyed.set(modPath, unkeyed == "" ? "" : `instances routed to ${unkeyed} have no content key`);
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
		if (n.kind == NodeKind.MacroDecl) kind = "declares a macro";
		else if (n.kind == NodeKind.MacroInvocation && invokedMacroSym(ctx, n) != null) kind = "invokes a macro";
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
}

// Before any head runs: whether each module's key and recorded reads still hold, and from that which modules are valid, a module being valid when it and everything it imports still match.
export function rwProbeAll(rw: RwState, order: string[], raws: HashMap<string, string>, asyncBodies: HashSet<string>, closures: HashMap<string, HashSet<string>>, overridesNow: (key: string) => string | null, ctorBound: HashMap<string, string>): void {
	const t0 = performance.now();
	const own = new HashMap<string, boolean>();
	for (const modPath of order) {
		const key = rw.keys.get(modPath) ?? "";
		own.set(modPath, false);
		if (key == "") {
			rw.why.set(modPath, rw.unkeyed.get(modPath) ?? "unkeyed");
			continue;
		}
		const probe = probeStageT(rw.dir, modPath, rwGuard(rw, modPath, raws.get(modPath)!));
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
			} else throw new Error(`internal: lowered unit of ${modPath} records a read of kind '${r[0]}' that nothing can ask again`);
		}
		if (why != "") {
			rw.why.set(modPath, why);
			continue;
		}
		own.set(modPath, true);
		rw.probes.set(modPath, probe);
	}
	for (const modPath of order) {
		if (own.get(modPath) != true) continue;
		let bad = "";
		for (const path of closures.get(modPath)!) if (own.get(path) != true) bad = path;
		if (bad != "") rw.why.set(modPath, "an import is not valid");
		else rw.valid.set(modPath, true);
	}
	rw.loadMs += performance.now() - t0;
}

// At the module's head turn: load its unit in place of its head and tail, or say why not.
export function rwLoad(rw: RwState, modPath: string, ctx: CheckerContext): RwVerdict {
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
	for (const r of probe.refs) {
		if (rw.reg.unitIds.get(r[0]) != r[1]) {
			v.reason = "claims from a module that is not loaded";
			const have = rw.reg.unitIds.get(r[0]);
			v.detail = `${r[0]} wanted ${r[1].substring(0, 8)}, ${have == null ? "not loaded" : "loaded as " + have.substring(0, 8)}, position ${rw.position.get(r[0]) ?? -1} of ${rw.position.get(modPath) ?? -1}`;
			return v;
		}
	}
	const open = openStageT(probe, modPath, ctx, rw.reg);
	const pub = stageTPub(open);
	for (const binding of pub.pub.flagBindings) {
		if (hasModuleFlag(binding)) {
			v.reason = "a module flag was made earlier";
			return v;
		}
	}
	rw.reg.unitIds.set(modPath, rw.keys.get(modPath)!);
	for (const op of pub.pub.ops) noteMinter(rw.reg, op.sym, modPath);
	for (const f of pub.pub.flagSyms) rw.reg.mintedBy.set(f, modPath);
	rw.probes.delete(modPath);
	rw.loadMs += performance.now() - t0;
	v.loaded = true;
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
			rw.reg.unitIds.set(modPath, guard.key);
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
	for (const modPath of written) {
		const moved = snapMoved(rw.snaps.get(modPath)!);
		let why = moved.refusal == "" ? "" : `a symbol or type moved after its tail (${moved.refusal})`;
		if (why == "") {
			for (const owner of unitOwners(rw.units.get(modPath)!)) {
				if (dead.has(owner) || rw.stubs.has(owner)) why = `it names ${owner}, which has no unit`;
			}
		}
		if (why != "") {
			dead.set(modPath, why);
			rwCount(rw, why.startsWith("it names") ? "no unit written: its owner has no unit" : "no unit written: a symbol or type moved after its tail");
			rw.listing.push(`lowered unit: not written ${modPath} (${why})`);
			rw.stubs.set(modPath, stageTStub(modPath, rwGuard(rw, modPath, byPath.get(modPath)!), loweredReadRows(modPath), why));
			continue;
		}
		const text = rw.units.get(modPath)!;
		writeStageT(rw.dir, modPath, rw.keys.get(modPath)!, moved.rows.length == 0 ? text : `${text}\n${moved.rows.join("\n")}`);
		rw.written += 1;
	}
	for (const modPath of rw.stubs.keys()) writeStageT(rw.dir, modPath, rw.keys.get(modPath)!, rw.stubs.get(modPath)!);
	rw.writeMs += performance.now() - t0;
}

export function rwLine(rw: RwState): string {
	const parts: string[] = [];
	for (const reason of rw.reasons.keys()) parts.push(`[${reason}]x${rw.reasons.get(reason)}`);
	parts.sort();
	return `lowered: loaded=${rw.loaded} transformed=${rw.transformed} written=${rw.written} restarted=0 ${parts.join(" ")} (load ${Math.round(rw.loadMs)}ms, encode ${Math.round(rw.encodeMs)}ms, write ${Math.round(rw.writeMs)}ms)`;
}
