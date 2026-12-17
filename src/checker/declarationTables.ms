import { Node, Symbol } from "../ast/node";

export class DefaultsRows {
	checked: Node[] = [];
	stored: Node[] = [];
	sources: Node[] = [];
}

export class DefaultsTables {
	checked: HashSet<Node> = new HashSet<Node>();
	sources: HashMap<Node, Node> = new HashMap<Node, Node>();
	log: DefaultsRows = new DefaultsRows();
}

export interface CtorRow {
	owner: Symbol;
	routine: Symbol;
}

export class CtorTables {
	capture: CtorRow[] | null = null;
	variantDecls: HashMap<Symbol, Node> = new HashMap<Symbol, Node>();
	adoptedImpls: HashMap<Symbol, Symbol> = new HashMap<Symbol, Symbol>();
	adoptedSignatures: HashMap<Symbol, Symbol[]> = new HashMap<Symbol, Symbol[]>();
	adoptedBodies: HashMap<Symbol, Symbol[]> = new HashMap<Symbol, Symbol[]>();
}
