import { Node, Symbol, Type } from "../ast/node";
import type { CheckerContext } from "./context";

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

export enum AnnotationWrap {
	RefArray,
	Vec,
	SizedArray,
	Promise,
	Iterator,
	IteratorResult,
	BitSet,
	Span,
	Borrow,
	Ptr,
	Cursor,
	Ref,
	Arc,
	Locked,
	Owned,
	Unowned,
	Readonly,
	ReadonlyArray,
	CFunction,
	JsFunction,
	NoThrow,
}

export interface ForwardNullable {
	target: Type;
	members: Type[];
}

export interface ForwardOwner {
	owner: Type;
	member: Type;
}

export interface ForwardWrap {
	target: Type;
	inner: Type;
	wrap: AnnotationWrap;
	ctx: CheckerContext;
	line: int32;
	col: int32;
}

export class ForwardTables {
	nullables: ForwardNullable[] = [];
	owners: ForwardOwner[] = [];
	wraps: ForwardWrap[] = [];
	retainedTypeParams: HashMap<Symbol, Type[]> = new HashMap<Symbol, Type[]>();
}
