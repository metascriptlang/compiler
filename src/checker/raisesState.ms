import { Node, Symbol, Type } from "../ast/node";
import type { ModuleNameRoots } from "../codegen/c/names";

export enum CallRaise { Never, Can, AsBody }

export interface RoutineInfo {
	id: int32;
	sym: Symbol;
	unit: int32;
	raises: boolean;
	readsErrorFlag: boolean;
	callers: int32[];
	destroyCallers: int32[];
}

export interface RaiseTables {
	raisesNothing: HashSet<Symbol>;
	leavesErrorFlagUnread: HashSet<Symbol>;
	closureTargets: HashMap<Symbol, Cursor<Readonly<Symbol>>>;
	tempWrites: HashMap<Symbol, int32>;
	tempWriteUnits: HashMap<Symbol, int32>;
	bodies: HashSet<Symbol>;
	bodyUnits: HashMap<Symbol, int32>;
	programUnits: HashMap<Node, int32>;
	reloadable: boolean[];
	views: HashSet<string>[];
	unitPaths: string[];
	ops: HashMap<string, Symbol>;
	roots: ModuleNameRoots;
}

export function freshRaiseTables(ops: HashMap<string, Symbol>, roots: ModuleNameRoots): RaiseTables {
	return {
		raisesNothing: new HashSet<Symbol>(),
		leavesErrorFlagUnread: new HashSet<Symbol>(),
		closureTargets: new HashMap<Symbol, Cursor<Readonly<Symbol>>>(),
		tempWrites: new HashMap<Symbol, int32>(),
		tempWriteUnits: new HashMap<Symbol, int32>(),
		bodies: new HashSet<Symbol>(),
		bodyUnits: new HashMap<Symbol, int32>(),
		programUnits: new HashMap<Node, int32>(),
		reloadable: [],
		views: [],
		unitPaths: [],
		ops: ops,
		roots: roots,
	};
}

// A unit whose tree this build holds unchanged, standing in the walk by the raise rows and raise reads its stored unit holds; `syms` are the symbols its rows can name.
export class StoodRaises {
	rows: string[] = [];
	reads: string[] = [];
	keys: UnitKeys = new UnitKeys();
}

// What the walk of one unit's tree adds to the tables, held by a kept session for as long as it keeps the same tree, so a later build adds it again in place of walking the tree.
// Indexes are the unit's own: a call's owner counts the unit's routines, a call's value and a value's parent count its statement values; -1 is none.
export class KeptRaiseWalk {
	routines: Symbol[] = [];
	routineRaises: boolean[] = [];
	routineReads: boolean[] = [];
	values: Node[] = [];
	valueParents: int32[] = [];
	calls: Node[] = [];
	callOwners: int32[] = [];
	callValues: int32[] = [];
	writes: Symbol[] = [];
	writeValues: (Node | null)[] = [];
	classes: int32[] = [];
	settled: SettledRaises | null = null;
}

// A held unit's call verdicts from the build that last marked its tree, with the whole-program facts they were classified from.
export class SettledRaises {
	verdicts: CallRaise[] = [];
	targets: (Symbol | null)[] = [];
	destroys: int32[] = [];       // per call: index in `consulted` of the routine its destroy edge reaches, -1 none
	consulted: Cursor<Readonly<Symbol>>[] = [];
	facts: string[] = [];
	bounds: int32[] = [];         // per consulted symbol: index of the closure it is bound to, -1 none
	destroyTypes: Cursor<Readonly<Type>>[] = [];
	destroyOps: int32[] = [];     // per destroy type: index of the op found for it, -1 none
	finals: Symbol[] = [];
	finalRaises: boolean[] = [];
}

export class HeldUnit {
	walk: KeptRaiseWalk;
	unit: int32;
	routineAt: int32;
	callAt: int32;
	constructor(walk: KeptRaiseWalk, unit: int32, routineAt: int32, callAt: int32) {
		this.walk = walk;
		this.unit = unit;
		this.routineAt = routineAt;
		this.callAt = callAt;
	}
}

// A row names one of its unit's own top-level routines, else one of its locals, instances, lifted hooks or written variables, else a routine another unit declares, else any symbol of the unit.
// Every key spells its symbol's name between separators, so only the symbols carrying a name the key holds are spelled; one whose name a key need not spell is always a candidate.
export class UnitKeys {
	syms: Symbol[] = [];
	own: Symbol[] = [];
	others: (key: string) => Symbol | null = (key: string): Symbol | null => null;
	byName: HashMap<string, int32[]> | null = null;
	always: int32[] = [];
	ops: int32[] = [];
	ownKeyed: HashMap<string, Symbol> | null = null;
	ownLoose = new HashSet<Symbol>();
	ownOps: HashMap<string, Symbol> | null = null;
	spelled = new HashMap<int32, string>();
	found = new HashMap<string, Symbol>();
	opKeys: HashMap<Symbol, string> | null = null;
}

export class RaisesState {
	tables: RaiseTables;
	liftedOpsRaise: boolean;
	stoodReadsCapture: string[] | null;
	keptRoutines: HashMap<Symbol, RoutineInfo> | null;
	keptOrder: RoutineInfo[];
	keptCallFlags: string[] | null;
	marksOn: boolean;
	marks: string[];
	rowsB: boolean;
	leftMarked: boolean[];
	rowUnitsCollected: int32;
	checkSettled: boolean;
	routines: HashMap<Symbol, RoutineInfo>;
	order: RoutineInfo[];
	statementValues: Node[];
	valueParents: int32[];
	valueRaises: boolean[];
	openValue: int32;
	calls: Node[];
	callOwners: int32[];
	callValues: int32[];
	callTargets: int32[];
	callVerdicts: CallRaise[];
	callUnits: int32[];
	valueUnits: int32[];
	walkUnit: int32;
	marking: boolean;
	markUnitCount: int32;
	walkInfo: RoutineInfo | null;
	walkCaught: boolean;
	classesHoldRoutines: boolean;
	walkInClass: boolean;
	walkedClasses: RoutineInfo[];
	sharedWriteRows: string[];
	sharedWriteUnits: int32[];
	repeatedBodies: Symbol[];
	repeatedBodyUnits: int32[];
	stoodEdges: string[];
	stoodEdgeUnits: int32[];
	lateWalk: boolean;
	walkRepeated: boolean;
	walkWrites: KeptRaiseWalk | null;
	settle: boolean;
	callees: Cursor<Readonly<Symbol>>[];
	callCallees: int32[];
	heldUnits: HeldUnit[];
	settledUnits: HeldUnit[];
	opKeys: HashMap<string, Symbol> | null;
	stoodRowKeys: HashMap<RoutineInfo, string>;
	stoodUnits: (UnitKeys | null)[];
	opKeysNow: HashMap<Symbol, string> | null;
}

export function createRaisesState(): RaisesState {
	return {
		tables: freshRaiseTables(new HashMap<string, Symbol>(), { compiler: "", packages: "", project: "", uniqueNames: new HashMap<string, string>() }),
		liftedOpsRaise: true,
		stoodReadsCapture: null,
		keptRoutines: null,
		keptOrder: [],
		keptCallFlags: null,
		marksOn: false,
		marks: [],
		rowsB: false,
		leftMarked: [],
		rowUnitsCollected: 0,
		checkSettled: false,
		routines: new HashMap<Symbol, RoutineInfo>(),
		order: [],
		statementValues: [],
		valueParents: [],
		valueRaises: [],
		openValue: -1,
		calls: [],
		callOwners: [],
		callValues: [],
		callTargets: [],
		callVerdicts: [],
		callUnits: [],
		valueUnits: [],
		walkUnit: 0,
		marking: false,
		markUnitCount: 0,
		walkInfo: null,
		walkCaught: false,
		classesHoldRoutines: false,
		walkInClass: false,
		walkedClasses: [],
		sharedWriteRows: [],
		sharedWriteUnits: [],
		repeatedBodies: [],
		repeatedBodyUnits: [],
		stoodEdges: [],
		stoodEdgeUnits: [],
		lateWalk: false,
		walkRepeated: false,
		walkWrites: null,
		settle: false,
		callees: [],
		callCallees: [],
		heldUnits: [],
		settledUnits: [],
		opKeys: null,
		stoodRowKeys: new HashMap<RoutineInfo, string>(),
		stoodUnits: [],
		opKeysNow: null,
	};
}
