import { Node, Symbol, Type } from "../ast/node";
import { TypeHold, swapHeldTypes, activeTypeHold, openGenerationHold, typeOwner, symbolOwner, createArray, int32Type, copyTypeShallow, createReadonlyView, withoutReadonlyView } from "./types";
import { swapHeldSymbols } from "./symbol";
import { env } from "std/process";

let _live: int32 = 0;

export class CompileArena {
	symbols: Symbol[] = [];
	types: TypeHold = new TypeHold();
	uses: CompileArena[] = [];  // a lowering generation's: the generations whose kept units its build lowered beside
	nodes: Node[] = [];         // a lowering generation's: what its passes took out of a unit's tree that its symbols still name
	reads: HashSet<CompileArena> = new HashSet<CompileArena>(); // a check generation's: the generations its objects point into
	readLog: CompileArena[] = [];  // a running query's: the generations it read, until its seal hands them to its hold
	readSerials: HashSet<int32> = new HashSet<int32>(); // the serials in `readLog`
	modulePath: string = "";    // a check generation's: the module whose collect, bind or check it holds
	of: CompileArena | null = null; // a query's hold: the generation it seals, beside what the query's tree and context read
	serial: int32 = 0;
	constructor() {
		_live += 1;
		_serials += 1;
		this.serial = _serials;
		_liveSerials.add(this.serial);
	}
}

let _serials: int32 = 0;
const _liveSerials = new HashSet<int32>();
let _deaths: int32 = 0;

struct LiveGeneration {
	gen: Unowned<CompileArena>;
}

// A module's generations still alive, the current one and the replaced ones its readers hold, by serial.
const _moduleGenerations = new HashMap<string, HashMap<int32, LiveGeneration>>();

export function onDestroy(this gen: CompileArena): void {
	_live -= 1;
	_liveSerials.delete(gen.serial);
	_deaths += 1;
	if (_audit) _auditHolds.delete(gen.serial);
	const gens = _moduleGenerations.get(gen.modulePath);
	if (gens == null) return;
	gens.delete(gen.serial);
	if (gens.size == 0) _moduleGenerations.delete(gen.modulePath);
}

export function liveGenerations(): int32 {
	return _live;
}

// Counts generations freed so far: a table that outlives a check forgets the entries of a freed one when this moves.
export function generationDeaths(): int32 {
	return _deaths;
}

// The generations holding `types`, by serial: an entry of a table that outlives a check names its Types only while
// these live, because a freed generation leaves the Types the entry holds with dead Unowned edges.
export function generationsNaming(types: readonly Unowned<Type>[]): int32[] {
	const serials: int32[] = [];
	for (const t of types) {
		const owner = typeOwner(t);
		if (owner != null && !serials.includes(owner.serial)) serials.push(owner.serial);
	}
	return serials;
}

export function generationsLive(serials: readonly int32[]): boolean {
	for (const serial of serials) if (!_liveSerials.has(serial)) return false;
	return true;
}

export function openGeneration(modulePath: string = ""): CompileArena {
	const gen = new CompileArena();
	gen.modulePath = modulePath;
	if (modulePath != "") {
		const gens = _moduleGenerations.get(modulePath) ?? new HashMap<int32, LiveGeneration>();
		gens.set(gen.serial, { gen });
		_moduleGenerations.set(modulePath, gens);
	}
	openGenerationHold(gen.types);
	gen.types.arena = gen;
	gen.types.symbols = gen.symbols;
	return gen;
}

export interface GenerationFrame {
	gen: CompileArena | null;
	symbols: Symbol[];
	types: TypeHold;
}

let _current: CompileArena | null = null;

// The query whose hold is active: work moved under the process's hold (the prelude, the std unit) belongs to no query.
export function currentGeneration(): CompileArena | null {
	return _current != null && activeTypeHold() === _current.types ? _current : null;
}

// A kept db's query runs under the generation its memo will own: what it makes is held there and freed with it.
export function enterGeneration(gen: CompileArena): GenerationFrame {
	const frame: GenerationFrame = { gen: _current, symbols: swapHeldSymbols(gen.symbols), types: swapHeldTypes(gen.types) };
	_current = gen;
	return frame;
}

export function leaveGeneration(frame: GenerationFrame): void {
	swapHeldSymbols(frame.symbols);
	swapHeldTypes(frame.types);
	_current = frame.gen;
}

// The running query reads objects `used` holds, so `used` lives as long as the query's result does. A module's query
// reading its own earlier result takes over what it keeps by sharing it, so it holds none of its module's older generations.
// The read is an append and a serial: a routine that looks another module up, the emitters' lookups among them, releases
// nothing for it, so its callers' borrows stay cursors.
export function readsGenerationOf(used: CompileArena | null): void {
	const gen = currentGeneration();
	if (gen == null || used == null || used === gen) return;
	if (gen.modulePath != "" && used.modulePath == gen.modulePath) return;
	if (gen.readSerials.has(used.serial)) return;
	gen.readSerials.add(used.serial);
	gen.readLog.push(used);
}

// A query's result is sealed when its memo takes it: what the query read through its tree and context goes to a hold
// that its context and tree keep, and the generation itself keeps only the generations its own objects point into, so
// a reader that holds it through an export does not hold every generation the query once looked at.
export function sealGeneration(gen: CompileArena, held: CompileArena | null): CompileArena {
	const hold = held ?? new CompileArena();
	hold.modulePath = gen.modulePath;
	hold.of = gen;
	if (_audit) _auditHolds.set(hold.serial, { gen: hold });
	for (const read of gen.readLog) hold.reads.add(read);
	gen.readLog = [];
	gen.readSerials = new HashSet<int32>();
	hold.reads.add(gen);
	resealGeneration(gen);
	return hold;
}

// When a module's result is replaced, every generation of it still alive points again into the generations that hold
// its objects now: an object the newest check took over is held there, so a replaced generation a reader keeps holds the
// newest one, never the chain of checks between them.
// A reseal waits until the db settles (`settleGenerations`, after the LSP publishes an edit's diagnostics), so it costs
// the edit nothing and the collect, bind and check of one edit reseal their module once: until then an old generation
// still reads the generation an object moved from, which holds that object too.
const _resealsPending = new HashSet<string>();

export function resealModule(modulePath: string): void {
	_resealsPending.add(modulePath);
}

export function settleGenerations(): void {
	const paths: string[] = [];
	for (const path of _resealsPending) paths.push(path);
	_resealsPending.clear();
	for (const path of paths) resealModuleNow(path);
}

function resealModuleNow(modulePath: string): void {
	const gens = _moduleGenerations.get(modulePath);
	if (gens == null) return;
	const alive: CompileArena[] = [];
	for (const entry of gens.values()) alive.push(entry.gen);
	for (const gen of alive) resealGeneration(gen);
}

// The generations `gen`'s objects point into now, by the generation that holds each object they name: an object a newer
// generation took over is held there, so a replaced generation stops holding the ones its module's peers replaced.
export function resealGeneration(gen: CompileArena): void {
	const reads = new HashSet<CompileArena>();
	let from = "";
	const note = (owner: CompileArena | null, edge: string, name: string): void => {
		if (owner == null || owner === gen) return;
		reads.add(owner);
		if (_audit && owner.modulePath == gen.modulePath && gen.modulePath != "" && owner.serial < gen.serial) auditEdge(gen, `${from}.${edge} -> ${name}`);
	};
	const seeType = (edge: string, t: Readonly<Type> | null): void => {
		if (t != null) note(typeOwner(t), edge, `type ${t.kind.toString()} ${t.typeName}`);
	};
	const seeSymbol = (edge: string, sym: Readonly<Symbol> | null): void => {
		if (sym != null) note(symbolOwner(sym), edge, `symbol ${sym.name}`);
	};
	for (const t of gen.types.types) {
		if (_audit) from = `type ${t.kind.toString()} ${t.typeName}`;
		for (const c of t.typeChildren) seeType("typeChildren", c);
		seeType("typeReturn", t.typeReturn);
		seeType("typeExtra", t.typeExtra);
		seeType("typeParamDefault", t.typeParamDefault);
		for (const op of t.attachedOps) seeSymbol("attachedOps", op);
		seeSymbol("sym", t.sym);
		seeType("typeInst", t.typeInst);
		seeType("readonlyView", t.readonlyView);
		seeType("mutableView", t.mutableView);
		seeType("ownedType", t.ownedType);
		seeType("plainType", t.plainType);
		if (t.heldFields != null) for (const f of t.heldFields!) seeType("heldFields", f);
		seeSymbol("defaultsFrom", t.defaultsFrom);
	}
	for (const sym of gen.symbols) {
		if (_audit) from = `symbol ${sym.name}`;
		seeType("symbolType", sym.symbolType);
		for (const o of sym.overloads) seeSymbol("overloads", o);
		for (const s of sym.staticFields) seeSymbol("staticFields", s);
		seeSymbol("instantiatedFrom", sym.instantiatedFrom);
		if (sym.instanceArgs != null) for (const a of sym.instanceArgs!) seeType("instanceArgs", a);
		if (sym.instanceParams != null) for (const p of sym.instanceParams!) seeType("instanceParams", p);
		seeSymbol("ctorRoutine", sym.ctorRoutine);
		seeSymbol("ctorOwner", sym.ctorOwner);
		seeSymbol("borrowedFrom", sym.borrowedFrom);
		seeSymbol("staticOwner", sym.staticOwner);
		seeSymbol("typeParamOwner", sym.typeParamOwner);
		for (const p of sym.typeParams) seeType("typeParams", p);
		if (sym.subclasses != null) for (const c of sym.subclasses!) seeType("subclasses", c);
	}
	gen.reads = reads;
}

// MSC_HOLD_AUDIT=1 names each edge from a generation into an older generation of its own module: an object the newer
// check reaches that its module's earlier check made and the newer one did not take over, which keeps that check alive.
const _audit = env.get("MSC_HOLD_AUDIT") != "";
const _auditHolds = new HashMap<int32, LiveGeneration>();

function auditName(gen: CompileArena): string {
	const slash = gen.modulePath.lastIndexOf("/");
	return `${gen.of != null ? "hold" : "gen"} ${gen.modulePath.slice(slash + 1)}#${gen.serial}`;
}

// MSC_HOLD_AUDIT=1: the modules holding more than one generation, each generation's size and what reads it.
export function auditLiveGenerations(): string {
	if (!_audit) return "";
	const readers = new HashMap<int32, string[]>();
	const byModule = new HashMap<string, CompileArena[]>();
	for (const [path, gens] of _moduleGenerations) {
		const list: CompileArena[] = [];
		for (const entry of gens.values()) {
			const gen = entry.gen;
			list.push(gen);
			for (const read of gen.reads) {
				const by = readers.get(read.serial) ?? [];
				by.push(auditName(gen));
				readers.set(read.serial, by);
			}
		}
		byModule.set(path, list);
	}
	const holdsByModule = new HashMap<string, int32>();
	for (const entry of _auditHolds.values()) {
		const hold = entry.gen;
		holdsByModule.set(hold.modulePath, (holdsByModule.get(hold.modulePath) ?? 0) + 1);
		for (const read of hold.reads) {
			const by = readers.get(read.serial) ?? [];
			by.push(auditName(hold));
			readers.set(read.serial, by);
		}
	}
	let out = "";
	const sized: CompileArena[] = [];
	for (const gens of byModule.values()) for (const gen of gens) sized.push(gen);
	sized.sort((a: CompileArena, b: CompileArena): number => b.types.types.length - a.types.types.length);
	for (const gen of sized.slice(0, 6)) out += `\n[HOLD-TOP] ${auditName(gen)} ${gen.symbols.length}s/${gen.types.types.length}t`;
	for (const [path, gens] of byModule) {
		let types = 0;
		for (const gen of gens) types += gen.types.types.length as int32;
		out += `\n[HOLD-MOD] ${path} ${gens.length} ${types}`;
	}
	for (const [path, count] of holdsByModule) if (count > 1) out += `\n[HOLD-LIVE] ${count} holds of ${path}`;
	for (const [path, gens] of byModule) {
		if (gens.length < 2) continue;
		for (const gen of gens) {
			const by = readers.get(gen.serial) ?? [];
			out += `\n[HOLD-LIVE] ${auditName(gen)} ${gen.symbols.length}s/${gen.types.types.length}t read by ${by.length}: ${by.slice(0, 6).join(", ")}`;
		}
	}
	return out;
}
const _audited = new HashSet<string>();

function auditEdge(gen: CompileArena, edge: string): void {
	const line = `${gen.modulePath}: ${edge}`;
	if (_audited.has(line)) return;
	_audited.add(line);
	console.error(`[HOLD-AUDIT] ${line}`);
}

test "a view cached on a generation's type is held by that generation, also when a session's hold makes it" {
	const gen = openGeneration();
	const frame = enterGeneration(gen);
	const list = copyTypeShallow(createArray(int32Type()));
	const readonlyShell = copyTypeShallow(createReadonlyView(copyTypeShallow(list)));
	leaveGeneration(frame);
	const outer = swapHeldTypes(new TypeHold());
	const readonly = createReadonlyView(list);
	const mutable = withoutReadonlyView(readonlyShell);
	swapHeldTypes(outer);
	assert typeOwner(list) === gen && typeOwner(readonlyShell) === gen;
	assert typeOwner(readonly) === gen && list.readonlyView === readonly;
	assert typeOwner(mutable) === gen && readonlyShell.mutableView === mutable;
}
