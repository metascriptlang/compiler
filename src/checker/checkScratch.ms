import { Node, Symbol, Type, SourceLocation } from "../ast/node";
import type { Scope } from "./symbol";
import type { CheckerContext } from "./context";

export interface OwnInitializer {
	sym: Symbol;
	scope: Cursor<Scope>;
	held: Node[];
	annotated: boolean;
}

export class DefaultReferenceCheck {
	ctx: CheckerContext;
	declared: Type[];
	index: int32;
	valid: boolean;
	location: SourceLocation;
}

export class CheckScratch {
	invokedScopes: Cursor<Scope>[] = [];
	ownInitializers: OwnInitializer[] = [];
	heldScopes: Cursor<Scope>[] = [];
	objectLiteralsOpen: int32 = 0;
	literalFunctionsOpen: int32 = 0;
	probedToString: Node | null = null;
	inferScope: Type[] = [];
	inferDeclared: Unowned<Type>[] | null = null;
	defaultReferenceCheck: DefaultReferenceCheck | null = null;
}
