import { Node, Symbol, Type, FlowNode } from "../ast/node";

export class AssignmentWrite {
	name: string;
	sym: Symbol | null;
	at: int32;
	nested: boolean;
	open: int32[];

	constructor(name: string, sym: Symbol | null, at: int32, nested: boolean, open: int32[]) {
		this.name = name;
		this.sym = sym;
		this.at = at;
		this.nested = nested;
		this.open = open;
	}
}

export class ContainerAssignments {
	ordinal: int32 = 0;
	ordinals: HashMap<Node, int32> = new HashMap<Node, int32>();
	writes: AssignmentWrite[] = [];
	statementStart: int32[] = [];
	statementEnd: int32[] = [];
	open: int32[] = [];
	shadowed: string[] = [];
}

export class AliasPath {
	from: FlowNode;
	reachesStart: boolean = false;
	writers: FlowNode[] = [];
	constructor(from: FlowNode) { this.from = from; }
}

// The members an enum or a union of its members still holds after `!== member`;
// nothing left is `never`. A read of the reference widens a partial remainder back to the enum.
// A member set is one interned union over one literal per member, so a remainder costs a scan, not a union build.
export class EnumFacts {
	literals: Type[] = [];
	index: HashMap<string, int32> = new HashMap<string, int32>();
	remainders: HashMap<string, Type> = new HashMap<string, Type>();
}

export class FlowMemos {
	containerAssignments: HashMap<Node, ContainerAssignments> = new HashMap<Node, ContainerAssignments>();
	lastAssignments: HashMap<Symbol, int32> = new HashMap<Symbol, int32>();
	closureContainers: HashMap<Node, Node> = new HashMap<Node, Node>();
	aliasPaths: HashMap<Node, AliasPath> = new HashMap<Node, AliasPath>();
	enumFacts: HashMap<Type, EnumFacts> = new HashMap<Type, EnumFacts>();
	narrowDepth: int32 = 0;
}
