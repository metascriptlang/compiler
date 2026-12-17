import { Node, Symbol, Type, SourceLocation, AttachedOp } from "../ast/node";
import type { CheckerContext } from "./context";
import type { Scope } from "./symbol";
import type { CompileArena } from "./generation";

export interface ModuleCtxRegistry {
	ctxs: HashMap<string, CheckerContext>;
	programs: HashMap<string, Node>;
	programGenerations: HashMap<string, CompileArena>;  // in a kept db, the generation that holds a registered program's Symbols
	inCheck: HashMap<string, CheckerContext>;
}

export function createModuleCtxRegistry(): ModuleCtxRegistry {
	return { ctxs: new HashMap<string, CheckerContext>(), programs: new HashMap<string, Node>(), programGenerations: new HashMap<string, CompileArena>(), inCheck: new HashMap<string, CheckerContext>() };
}

export interface ModuleBinder {
	bound: (modulePath: string) => CheckerContext | null;
	makeCurrent: (modulePath: string) => void;
}

export interface InstanceHookCheck {
	sym: Symbol;
	generic: Symbol;
	hook: string;
	ownerName: string;
	at: SourceLocation;
}

export interface InstanceHook {
	concreteTypes: readonly Unowned<Type>[];
	op: AttachedOp;
	sym: Symbol;
	host: string;
}

export interface HostedHook {
	owner: Symbol;
	hook: InstanceHook;
}

export interface HookedInstance {
	owner: Symbol;
	type: Type;
	hosted: boolean;
}

export interface ScannedInstance {
	type: Type;
	host: string;
	hooked: boolean;
}

export interface HookScan {
	owner: Symbol;
	type: Type;
}

export class InstantiationProfile {
	calls: int64 = 0;
	hits: int64 = 0;
	misses: int64 = 0;
	time: float64 = 0;
	bodyTime: float64 = 0;
}

export class InstantiationState {
	modules: ModuleCtxRegistry = createModuleCtxRegistry();
	binder: ModuleBinder | null = null;
	preludeViews: HashMap<CheckerContext, HashMap<string, CheckerContext>> = new HashMap<CheckerContext, HashMap<string, CheckerContext>>();
	localGenerics: HashMap<Symbol, Scope> = new HashMap<Symbol, Scope>();
	localInstances: HashMap<Symbol, Node[]> = new HashMap<Symbol, Node[]>();
	placedInstances: HashMap<Symbol, Symbol> = new HashMap<Symbol, Symbol>();
	instanceHomes: HashMap<Symbol, string> = new HashMap<Symbol, string>();
	hookChecks: InstanceHookCheck[] = [];
	hooks: HashMap<Symbol, InstanceHook[]> = new HashMap<Symbol, InstanceHook[]>();
	hookScannedInstances: HashMap<Symbol, ScannedInstance[]> = new HashMap<Symbol, ScannedInstance[]>();
	hookInstanceTypes: HashMap<Symbol, Type[]> = new HashMap<Symbol, Type[]>();
	hookScans: HookScan[] = [];
	hookChanges: int32 = 0;
	hookTouches: int32 = 0;
	hooksHeld: boolean = false;
	profile: InstantiationProfile = new InstantiationProfile();
	templateDepth: int32 = 0;
	gensymCounter: int32 = 0;
	// Types the destructor lift walked and found reaching no array of a distinct type, while no body was instantiated since.
	freeOfDistinctArrays: HashSet<Type> = new HashSet<Type>();
	freeOfDistinctArraysEpoch: int32 = -1;
}
