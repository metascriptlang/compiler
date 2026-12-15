import { Node, Symbol, Type } from "../ast/node";
import { EffectCause, LentUse } from "./effectsState";
import type { CheckerContext } from "./context";

export interface HandleKey {
	any: boolean;
	text: boolean;
	elem: Type | null;
	cell: int32;
	place: string;
	inPlace: boolean;
}

export interface ParamResize {
	param: Symbol | null;
	at: int32;
	key: HandleKey;
}

export interface ResizeSummary {
	unknown: boolean;
	opaque: boolean;
	keys: HandleKey[];
	outside: HandleKey[];
	viaParams: ParamResize[];
	paramCalls: Symbol[];
	lendOnly: HandleKey[];
	writes: boolean;
	leavesRunning: boolean;
	stopped: boolean;
	writesAtStop: boolean;
}

export interface PendingLend {
	input: int32;
	capture: Symbol | null;
	task: Node;
}

export interface ReachInput {
	input: int32;
	capture: Symbol | null;
	cause: EffectCause | null;
	group: int32;
	relayedTo: Symbol[];
	returned: boolean;
}

export interface ReachTables {
	done: HashMap<Node, ReachInput[]>;
	open: HashMap<Node, ReachInput[]>;
	index: HashMap<Node, int32>;
	low: HashMap<Node, int32>;
	stack: Node[];
	counter: int32;
	current: Node | null;
	self: Node[];
	settling: int32;
	late: Node[];
}

export function emptyReachTables(): ReachTables {
	return { done: new HashMap<Node, ReachInput[]>(), open: new HashMap<Node, ReachInput[]>(), index: new HashMap<Node, int32>(), low: new HashMap<Node, int32>(),
		stack: [], counter: 0, current: null, self: [], settling: 0, late: [] };
}

// Kept: an actor's lent parameter, every way a callee could keep or change it. Task: a spawn's
// BORROW captures, where writes and stores are refused by the worker checks and what is left is
// a frame that counts the lent value on the task's thread. Lends: a parameter the routine hands
// to a spawn whose task holds it in such a frame.
export enum LentScan {
	Kept,
	Task,
	Lends,
}

export interface LentMemo {
	decl: Node;
	input: int32;
	scan: LentScan;
	use: LentUse | null;
	index: int32;
	low: int32;
}

export interface RoutineReachMemo {
	done: HashMap<Node, boolean>;
	index: HashMap<Node, int32>;
	low: HashMap<Node, int32>;
	stack: Node[];
	counter: int32;
	current: Node | null;
}

export function emptyRoutineReach(): RoutineReachMemo {
	return { done: new HashMap<Node, boolean>(), index: new HashMap<Node, int32>(), low: new HashMap<Node, int32>(), stack: [], counter: 0, current: null };
}

export interface LendsAwaitingCycle {
	ctx: CheckerContext;
	program: Node;
}

export class PartitionsState {
	resizeDone: HashMap<Symbol, ResizeSummary> = new HashMap<Symbol, ResizeSummary>();
	resizeOpen: HashMap<Symbol, ResizeSummary> = new HashMap<Symbol, ResizeSummary>();
	resizeStack: Symbol[] = [];
	resizeCyclic: boolean = false;
	lendScansOpen: Node[] = [];
	routineValuesDone: HashMap<Node, ResizeSummary> = new HashMap<Node, ResizeSummary>();
	routineValuesByParamDone: HashMap<Node, ResizeSummary> = new HashMap<Node, ResizeSummary>();
	madeDone: HashMap<Node, boolean> = new HashMap<Node, boolean>();
	madeScansOpen: Node[] = [];
	madeCuts: int32 = 0;
	leaverScansOpen: Node[] = [];
	pendingDone: HashMap<Node, PendingLend[]> = new HashMap<Node, PendingLend[]>();
	pendingOpen: HashMap<Node, PendingLend[]> = new HashMap<Node, PendingLend[]>();
	pendingStack: Node[] = [];
	pendingCyclic: boolean = false;
	reach: ReachTables = emptyReachTables();
	// Summaries made under lentScan read a call's result by what the callee returns; sharing them
	// with the module-state rule would make its refusals depend on which scan ran first.
	idleReach: ReachTables = emptyReachTables();
	lentScan: boolean = false;
	reachContext: CheckerContext | null = null;
	lentMemo: HashMap<Node, LentMemo[]> = new HashMap<Node, LentMemo[]>();
	lentOpen: LentMemo[] = [];
	lentStack: LentMemo[] = [];
	lentCounter: int32 = 0;
	lendsToTask: RoutineReachMemo = emptyRoutineReach();
	holdsInFrame: RoutineReachMemo = emptyRoutineReach();
	lendsAwaitingCycle: LendsAwaitingCycle[] = [];
}
