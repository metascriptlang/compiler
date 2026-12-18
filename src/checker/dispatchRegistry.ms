import { Node, Symbol, Type } from "../ast/node";
import { EffectsState, createEffectsState } from "./effectsState";
import { RaisesState, createRaisesState } from "./raisesState";
import { FlowMemos } from "./flowMemos";
import { PartitionsState } from "./partitionsState";
import { InstantiationState } from "./instantiationState";
import { CheckWalk } from "./checkWalk";
import { DefaultsTables, CtorTables, ForwardTables } from "./declarationTables";
import { HeaderFacts } from "../module/cimport/emit";
import { TakenSubclassNotes } from "./types";

export interface DispMethodEntry {
	classSym: Symbol;
	methodName: string;
	sym: Symbol;
	overloaded: boolean;
	version: int32;
}

export interface DispatchRecords {
	classSyms: Symbol[];
	methodNames: string[];
	methodSyms: Symbol[];
}

// The flag each module binding read before its declaration is guarded by, in the order they were made.
export class ModuleFlagTable {
	flags: HashMap<Symbol, Symbol> = new HashMap<Symbol, Symbol>();
	order: Symbol[] = [];
}

// The runtime routines a lowering names that no module declares, one symbol per name; sealed while C modules are emitted in parallel.
export class GeneratedProcs {
	syms: HashMap<string, Symbol> = new HashMap<string, Symbol>();
	sealed: boolean = false;
}

// The symbols and types a compile's macro code names by handle (NIM-REF CT-20): a baked handle lives as long as the compile, a bound one as long as the expansion that marshalled it.
export class MetaHandles {
	boundSyms: Symbol[] = [];
	boundTypes: Type[] = [];
	bakedSyms: Symbol[] = [];
	bakedTypes: Type[] = [];
}

export type DispatchReadSink = (classSym: Symbol, methodName: string) => void;

export class DispatchRegistry {
	entries: DispMethodEntry[];
	byClass: HashMap<Symbol, DispMethodEntry[]>;
	bySym: HashMap<Symbol, DispMethodEntry>;
	capture: DispatchRecords | null;
	version: int32;
	readSink: DispatchReadSink | null;
	observer: DispatchReadSink | null;
	seeded: HashSet<DispatchRecords>;
	boundModules: HashSet<string>;
	unloadedModules: HashSet<string>;
	effects: EffectsState;
	raises: RaisesState;
	flow: FlowMemos;
	partitions: PartitionsState;
	instantiation: InstantiationState;
	headers: HeaderFacts;
	walk: CheckWalk;
	defaults: DefaultsTables;
	ctors: CtorTables;
	reach: HashMap<Type, Type[]>;
	forward: ForwardTables;
	takenSubclassNotes: TakenSubclassNotes;
	moduleFlags: ModuleFlagTable;
	jsProgramScope: boolean;  // a JS bundle is one module scope, so its modules share the claim C makes over one image
	jsProgramActors: boolean | null;  // whether any module of this JS build declares an actor, decided before any is lowered
	takenOver: HashMap<Symbol, Node>;  // the declaration that replaced a dropped one, for its symbol: a C build's lowering fills it
	ownedCycles: boolean;  // the build counts owned edges as plain ones when it classifies cycles (a debug or test build)
	generatedProcs: GeneratedProcs;
	metaHandles: MetaHandles;
}

export function createDispatchRegistry(): DispatchRegistry {
	return {
		entries: [],
		byClass: new HashMap<Symbol, DispMethodEntry[]>(),
		bySym: new HashMap<Symbol, DispMethodEntry>(),
		capture: null,
		version: 0,
		readSink: null,
		observer: null,
		seeded: new HashSet<DispatchRecords>(),
		boundModules: new HashSet<string>(),
		unloadedModules: new HashSet<string>(),
		effects: createEffectsState(),
		raises: createRaisesState(),
		flow: new FlowMemos(),
		partitions: new PartitionsState(),
		instantiation: new InstantiationState(),
		headers: new HeaderFacts(),
		walk: new CheckWalk(),
		defaults: new DefaultsTables(),
		ctors: new CtorTables(),
		reach: new HashMap<Type, Type[]>(),
		forward: new ForwardTables(),
		takenSubclassNotes: new TakenSubclassNotes(),
		moduleFlags: new ModuleFlagTable(),
		jsProgramScope: false,
		jsProgramActors: null,
		takenOver: new HashMap<Symbol, Node>(),
		ownedCycles: true,
		generatedProcs: new GeneratedProcs(),
		metaHandles: new MetaHandles(),
	};
}

export function copyDispatchRegistry(source: DispatchRegistry): DispatchRegistry {
	if (source.readSink != null || source.observer != null) {
		throw new Error("internal: cannot copy dispatch during a cached query");
	}
	const copy = createDispatchRegistry();
	const entries = new HashMap<DispMethodEntry, DispMethodEntry>();
	for (const entry of source.entries) {
		const item: DispMethodEntry = {
			classSym: entry.classSym,
			methodName: entry.methodName,
			sym: entry.sym,
			overloaded: entry.overloaded,
			version: entry.version,
		};
		entries.set(entry, item);
		copy.entries.push(item);
		const ofClass = copy.byClass.get(item.classSym);
		if (ofClass != null) ofClass.push(item);
		else copy.byClass.set(item.classSym, [item]);
	}
	source.bySym.forEach((entry: DispMethodEntry, sym: Symbol): void => {
		copy.bySym.set(sym, entries.get(entry)!);
	});
	copy.version = source.version;
	for (const seed of source.seeded) copy.seeded.add(seed);
	for (const path of source.boundModules) copy.boundModules.add(path);
	for (const path of source.unloadedModules) copy.unloadedModules.add(path);
	copy.generatedProcs = source.generatedProcs;
	return copy;
}
