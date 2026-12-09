import { env } from "std/process";
import {
	Node, NodeKind, NodeFlag,
	FunctionDeclData, MethodDeclData, FunctionExprData, ArrowFunctionData,
	MemberExprData, BinaryExprData, SwitchStmtData, CallExprData, BuiltinKind, TypeKind,
	DestructuringDeclData, ObjectPatternData, ForOfStmtData } from "../ast/node";
import { forEachChild } from "../ast/visitor";
import { isLogicalAssignOp } from "../ast/operators";
import { RoutineFlag, routineFlagSet } from "../checker/symbol";
import { routineKindFlag } from "../checker/context";
import { TransformContext, ModuleFact, reportTransformError, mayContain } from "./context";
import { isRuntimeProcSym } from "./util";
import { sharedProbe } from "./coercion/optionalChain";

const NO_FACTS = 0 as BitSet<ModuleFact>;

function routineFacts(flags: string): BitSet<ModuleFact> {
	if (flags == "") return NO_FACTS;
	const set = routineFlagSet(flags);
	const kind = routineKindFlag(flags);
	let facts = NO_FACTS;
	if (set.has(RoutineFlag.Async) || kind == "async" || kind == "async_generator") facts = facts.incl(ModuleFact.Async);
	if (set.has(RoutineFlag.Generator)) facts = facts.incl(ModuleFact.Generator);
	return facts;
}

function lowersAsNullish(op: string): boolean {
	return op == "??" || isLogicalAssignOp(op);
}

function isSpawnCall(node: Node): boolean {
	const sym = node.resolvedSym != null ? node.resolvedSym : (node.data as CallExprData).callee.resolvedSym;
	return sym != null && (sym.builtinKind == BuiltinKind.PromiseSpawn || isRuntimeProcSym(sym, "msSpawn"));
}

function isTupleLength(node: Node): boolean {
	const d = node.data as MemberExprData;
	return d.property == "length" && d.object.nodeType != null && d.object.nodeType.kind == TypeKind.Tuple;
}

function bindsMethod(node: Node): boolean {
	const d = node.data as DestructuringDeclData;
	if (d.destrPattern.kind != NodeKind.ObjectPattern) return false;
	for (const prop of (d.destrPattern.data as ObjectPatternData).patternProps) {
		if (prop.kind == NodeKind.ObjectPatternProp && prop.resolvedSym != null) return true;
	}
	return false;
}

function factIf(holds: boolean, f: ModuleFact): BitSet<ModuleFact> {
	return holds ? NO_FACTS.incl(f) : NO_FACTS;
}

export function factsOf(node: Node): BitSet<ModuleFact> {
	const own = match (node.kind) {
		NodeKind.FunctionDecl => routineFacts((node.data as FunctionDeclData).fnFlags),
		NodeKind.MethodDecl => routineFacts((node.data as MethodDeclData).methodFlags),
		NodeKind.FunctionExpr => routineFacts((node.data as FunctionExprData).funcExprFlags),
		NodeKind.ArrowFunction => routineFacts((node.data as ArrowFunctionData).arrowFlags),
		NodeKind.AwaitExpr => NO_FACTS.incl(ModuleFact.Await),
		NodeKind.CallExpr => factIf(isSpawnCall(node), ModuleFact.Spawn),
		NodeKind.DeferStmt => NO_FACTS.incl(ModuleFact.Defer),
		NodeKind.MemberExpr => factIf((node.data as MemberExprData).isOptional, ModuleFact.OptionalChain).union(factIf(isTupleLength(node), ModuleFact.TupleLength)),
		NodeKind.DestructuringDecl => factIf(bindsMethod(node), ModuleFact.MethodDestructuring),
		NodeKind.ConditionalExpr => factIf(sharedProbe(node) != null, ModuleFact.OptionalChain),
		NodeKind.BinaryExpr => factIf(lowersAsNullish((node.data as BinaryExprData).operator), ModuleFact.Nullish),
		NodeKind.SpreadExpr => NO_FACTS.incl(ModuleFact.Spread),
		NodeKind.SwitchStmt => factIf(!(node.data as SwitchStmtData).switchLowered, ModuleFact.Switch),
		NodeKind.IfStmt => factIf(node.flags.has(NodeFlag.WhenRaiser), ModuleFact.WhenRaiser),
		NodeKind.ForOfStmt => (node.data as ForOfStmtData).forOfAwait ? NO_FACTS.incl(ModuleFact.ForAwait).incl(ModuleFact.Async) : NO_FACTS,
		_ => NO_FACTS,
	};
	return node.flags.has(NodeFlag.WasAsync) ? own.incl(ModuleFact.Async) : own;
}

export function collectFacts(node: Node | null): BitSet<ModuleFact> {
	if (node == null) return NO_FACTS;
	let facts = factsOf(node);
	forEachChild(node, (child: Node): void => { facts = facts.union(collectFacts(child)); });
	return facts;
}

let factsCheckOn = env.get("MSC_FACTS_CHECK") == "1";
let factsMisses: int32 = 0;

export function factsCheckEnable(on: boolean): void {
	factsCheckOn = on;
	factsMisses = 0;
}

export function factsCheckMisses(): int32 {
	return factsMisses;
}

export function skipsModule(program: Node, ctx: TransformContext, need: BitSet<ModuleFact>, pass: string): boolean {
	if (mayContain(ctx, need)) return false;
	if (!factsCheckOn || !ctx.factsCollected) return true;
	const held = collectFacts(program).intersection(need);
	if (held.isEmpty()) return true;
	factsMisses += 1;
	reportTransformError(ctx, `internal: ${pass} would skip a module that holds ${held.toString()}, because the pass that made it left its fact unnoted (MSC_FACTS_CHECK)`, program.location);
	ctx.facts = ctx.facts.union(held);
	return false;
}
