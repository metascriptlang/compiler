import { Node, Symbol, Type } from "../ast/node";
import type { CheckerContext, ExtensionRegistry } from "./context";
import type { ModuleGraph } from "../module/graph";

export interface EffectCause {
	site: Node;
	text: string;
	advice?: string;
}

export interface EffectTable {
	impure: HashMap<Symbol, EffectCause>;
	pure: HashMap<Symbol, boolean>;
	pureIfOpenArePure: HashMap<Symbol, boolean>;
	open: Symbol[];
}

export function emptyTable(): EffectTable {
	return { impure: new HashMap<Symbol, EffectCause>(), pure: new HashMap<Symbol, boolean>(), pureIfOpenArePure: new HashMap<Symbol, boolean>(), open: [] };
}

export interface HeldSlot {
	decl: Node | null;
	name: string;
}

export interface WalkCaches {
	tables: EffectTable[];
	startsByModule: HashMap<string, boolean>;
	heldCalled: HashMap<Node, string[]>;
	heldQuiet: HashMap<Node, string[]>;
	heldOpen: HeldSlot[];
	paramStoreTables: EffectTable[];
	paramForeignTables: EffectTable[];
	forOfSources: HashMap<Symbol, Node>;
	assignedSources: HashMap<Symbol, Node[]>;
	heldSources: HashMap<Symbol, Node[]>;
	fieldSources: HashMap<Symbol, Node[]>;
	flowScanned: HashMap<Node, boolean>;
	resultSourceFound: HashMap<Node, EffectCause>;
	resultSourceNone: HashMap<Node, boolean>;
	sourceCuts: int32;
	returnedByBody: HashMap<Node, Node[]>;
}

export function emptyWalkCaches(): WalkCaches {
	return {
		tables: [emptyTable(), emptyTable(), emptyTable(), emptyTable(), emptyTable(), emptyTable(), emptyTable(), emptyTable(), emptyTable()],
		startsByModule: new HashMap<string, boolean>(),
		heldCalled: new HashMap<Node, string[]>(),
		heldQuiet: new HashMap<Node, string[]>(),
		heldOpen: [],
		paramStoreTables: [],
		paramForeignTables: [],
		forOfSources: new HashMap<Symbol, Node>(),
		assignedSources: new HashMap<Symbol, Node[]>(),
		heldSources: new HashMap<Symbol, Node[]>(),
		fieldSources: new HashMap<Symbol, Node[]>(),
		flowScanned: new HashMap<Node, boolean>(),
		resultSourceFound: new HashMap<Node, EffectCause>(),
		resultSourceNone: new HashMap<Node, boolean>(),
		sourceCuts: 0,
		returnedByBody: new HashMap<Node, Node[]>(),
	};
}

export interface DeferredCheck {
	site: Node;
	rule: string;
	check: (ctx: CheckerContext) => void;
}

export interface LentUse {
	site: Node;
	writes: boolean;
	action: string;
}

export class EffectsState {
	sideTable: EffectTable;
	spawnTable: EffectTable;
	actorReachTable: EffectTable;
	elsewhereTable: EffectTable;
	suspendTable: EffectTable;
	sharedConstTable: EffectTable;
	startTable: EffectTable;
	throwTable: EffectTable;
	runsJsTable: EffectTable;
	startsByModule: HashMap<string, boolean>;
	cycles: HashMap<string, string[]>;
	freshConsts: HashMap<Symbol, boolean>;
	pidConsts: HashMap<Symbol, boolean>;
	initHorizon: string;
	initWalks: HashMap<string, WalkCaches>;
	loadPositions: HashMap<string, int32>;
	heldCalled: HashMap<Node, string[]>;
	heldQuiet: HashMap<Node, string[]>;
	heldOpen: HeldSlot[];
	checkedModules: HashSet<string>;
	moduleGraph: ModuleGraph | null;
	paramStoreTables: EffectTable[];
	paramForeignTables: EffectTable[];
	sharedParams: string[];
	viewSyms: Symbol[];
	viewParams: string[];
	forOfSources: HashMap<Symbol, Node>;
	assignedSources: HashMap<Symbol, Node[]>;
	heldSources: HashMap<Symbol, Node[]>;
	fieldSources: HashMap<Symbol, Node[]>;
	flowScanned: HashMap<Node, boolean>;
	resultSourceFound: HashMap<Node, EffectCause>;
	resultSourceNone: HashMap<Node, boolean>;
	resultSourceOpen: Node[];
	sourceCuts: int32;
	returnedByBody: HashMap<Node, Node[]>;
	resultReach: ((value: Node) => EffectCause | null) | null;
	jsOnlyDecl: ((decl: Node) => boolean) | null;
	lentUse: ((method: Node, param: int32) => LentUse | null) | null;
	resolving: Symbol[];
	assumedOpen: boolean;
	uncheckedBodiesReported: boolean;
	inAsync: boolean;
	ownParams: string[];
	enclosingParams: string[];
	unitRoot: Node | null;
	unitModule: string;
	ownThis: boolean;
	ownResult: Type | null;
	deferred: DeferredCheck[];
	hookRegistry: ExtensionRegistry | null;
}

export function createEffectsState(): EffectsState {
	return {
		sideTable: emptyTable(),
		spawnTable: emptyTable(),
		actorReachTable: emptyTable(),
		elsewhereTable: emptyTable(),
		suspendTable: emptyTable(),
		sharedConstTable: emptyTable(),
		startTable: emptyTable(),
		throwTable: emptyTable(),
		runsJsTable: emptyTable(),
		startsByModule: new HashMap<string, boolean>(),
		cycles: new HashMap<string, string[]>(),
		freshConsts: new HashMap<Symbol, boolean>(),
		pidConsts: new HashMap<Symbol, boolean>(),
		initHorizon: "",
		initWalks: new HashMap<string, WalkCaches>(),
		loadPositions: new HashMap<string, int32>(),
		heldCalled: new HashMap<Node, string[]>(),
		heldQuiet: new HashMap<Node, string[]>(),
		heldOpen: [],
		checkedModules: new HashSet<string>(),
		moduleGraph: null,
		paramStoreTables: [],
		paramForeignTables: [],
		sharedParams: [],
		viewSyms: [],
		viewParams: [],
		forOfSources: new HashMap<Symbol, Node>(),
		assignedSources: new HashMap<Symbol, Node[]>(),
		heldSources: new HashMap<Symbol, Node[]>(),
		fieldSources: new HashMap<Symbol, Node[]>(),
		flowScanned: new HashMap<Node, boolean>(),
		resultSourceFound: new HashMap<Node, EffectCause>(),
		resultSourceNone: new HashMap<Node, boolean>(),
		resultSourceOpen: [],
		sourceCuts: 0,
		returnedByBody: new HashMap<Node, Node[]>(),
		resultReach: null,
		jsOnlyDecl: null,
		lentUse: null,
		resolving: [],
		assumedOpen: false,
		uncheckedBodiesReported: false,
		inAsync: false,
		ownParams: [],
		enclosingParams: [],
		unitRoot: null,
		unitModule: "",
		ownThis: false,
		ownResult: null,
		deferred: [],
		hookRegistry: null,
	};
}
