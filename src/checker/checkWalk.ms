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
}
