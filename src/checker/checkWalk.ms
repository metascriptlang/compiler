import { Node, Symbol, Type } from "../ast/node";
import type { Scope } from "./symbol";

export interface DiscardedCall {
	call: Node;
	sym: Symbol;
}

export interface SelfRead {
	read: Node;
	sym: Symbol;
	seen: Type;
}

export interface BlockPosition {
	stmts: Node[];
	at: int32;
	scope: Cursor<Scope>;
}

// Parameter `param` is handed, on every path, to parameter `calleeParam` of constructor `callee`.
export class Forward {
	param: int32;
	callee: Symbol;
	calleeParam: int32;
}

export class UnsettledCtor {
	routine: Symbol;
	forwards: Forward[];
}

export class CheckWalk {
	routinesInFlight: Symbol[] = [];
	methodsCheckedOnDemand: HashSet<Node> = new HashSet<Node>();
	bindingsCheckedOnDemand: HashMap<Node, Node[]> = new HashMap<Node, Node[]>();
	discardedInFlightCalls: DiscardedCall[] = [];
	selfReads: SelfRead[] = [];
	fieldsCheckedOnDemand: HashSet<Node> = new HashSet<Node>();
	fieldsInFlight: Node[] = [];
	blocksInFlight: BlockPosition[] = [];
	forwardLocals: HashSet<Symbol> = new HashSet<Symbol>();
	needPath: HashMap<Node, int32> = new HashMap<Node, int32>();
	unsettledCtors: UnsettledCtor[] = [];
	gettersOpen: Symbol[] = [];
}
