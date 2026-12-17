import { Node, Type, Symbol, SourceLocation, makeLoc } from "../ast/node";
import { CheckerContext, isEngineCheckMode } from "./context";
import { checkExpr, reportReadonlyField } from "./checkExprPass";
import { checkStmt, checkFunctionBody, checkLocalInstance, checkActorInstance, demandReturnType, demandBindingType, demandFieldType, selfReadType, undefinedVariableMessage } from "./checkPass";
import { instantiateGenericFunction, instantiateHooksInType, bindGenericTypeHook, actorInstanceType } from "./instantiate";

type EvalComptimeBlockFn = (node: Node, ctx: CheckerContext) => Node;
type ExpandMacroInvocationFn = (node: Node, ctx: CheckerContext, depth: int32) => Node;
type ApplyDecoratorsFn = (ctx: CheckerContext, program: Node) => void;
type ApplyModulePassesFn = (ctx: CheckerContext, program: Node) => void;
type DecoratorDefersFn = (ctx: CheckerContext, stmt: Node) => boolean;
type ApplyDecoratedStmtFn = (ctx: CheckerContext, stmt: Node, after: Node[]) => Node;

let evalComptimeBlockFn: EvalComptimeBlockFn = (node: Node, ctx: CheckerContext): Node => {
	throw new Error("internal: checker callback evalComptimeBlock was called before it was installed");
};

let expandMacroInvocationFn: ExpandMacroInvocationFn = (node: Node, ctx: CheckerContext, depth: int32): Node => {
	return node;
};
let applyDecoratorsFn: ApplyDecoratorsFn = (ctx: CheckerContext, program: Node): void => {
};
let applyModulePassesFn: ApplyModulePassesFn = (ctx: CheckerContext, program: Node): void => {
};
let decoratorDefersFn: DecoratorDefersFn = (ctx: CheckerContext, stmt: Node): boolean => {
	return false;
};
let applyDecoratedStmtFn: ApplyDecoratedStmtFn = (ctx: CheckerContext, stmt: Node, after: Node[]): Node => {
	return stmt;
};

export function callCheckExpr(ctx: CheckerContext, node: Node, expectedType: Type | null): void {
	checkExpr(ctx, node, expectedType);
}

export function checkInTypeSlot(ctx: CheckerContext, node: Node): void {
	const saved = ctx.typeExprSlot;
	ctx.typeExprSlot = node;
	checkExpr(ctx, node, null);
	ctx.typeExprSlot = saved;
}

export function callCheckStmt(ctx: CheckerContext, node: Node): void {
	checkStmt(ctx, node);
}

export function callCheckFunctionBody(ctx: CheckerContext, sym: Symbol, params: string[], body: Node, paramLocs: SourceLocation[] | null): Symbol[] {
	return checkFunctionBody(ctx, sym, params, body, paramLocs);
}

export function callCheckLocalInstance(ctx: CheckerContext, node: Node, declared: (sym: Symbol) => void): Symbol | null {
	return checkLocalInstance(ctx, node, declared);
}

export function callCheckActorInstance(ctx: CheckerContext, node: Node, declared: (sym: Symbol) => void): Symbol {
	return checkActorInstance(ctx, node, declared);
}

export function callActorInstanceType(ctx: CheckerContext, sym: Symbol, args: Unowned<Type>[]): Type | null {
	return actorInstanceType(ctx, sym, args);
}

export function callInstantiateGeneric(sym: Symbol, params: Type[], concreteTypes: Type[], ctx: CheckerContext, callLoc: SourceLocation): Symbol | null {
	return instantiateGenericFunction(sym, params, concreteTypes, ctx, callLoc);
}

export function callEvalComptimeBlock(node: Node, ctx: CheckerContext): Node {
	return evalComptimeBlockFn(node, ctx);
}

export function callExpandMacroInvocation(node: Node, ctx: CheckerContext, depth: int32): Node {
	return expandMacroInvocationFn(node, ctx, depth);
}

export function registerEvalComptimeBlock(fn: EvalComptimeBlockFn): void {
	evalComptimeBlockFn = fn;
}

export function registerExpandMacroInvocation(fn: ExpandMacroInvocationFn): void {
	expandMacroInvocationFn = fn;
}

export function callApplyDecorators(ctx: CheckerContext, program: Node): void {
	applyDecoratorsFn(ctx, program);
}

export function registerApplyDecorators(fn: ApplyDecoratorsFn): void {
	applyDecoratorsFn = fn;
}

export function callApplyModulePasses(ctx: CheckerContext, program: Node): void {
	applyModulePassesFn(ctx, program);
}

export function registerApplyModulePasses(fn: ApplyModulePassesFn): void {
	applyModulePassesFn = fn;
}

export function callDecoratorDefers(ctx: CheckerContext, stmt: Node): boolean {
	return decoratorDefersFn(ctx, stmt);
}

export function registerDecoratorDefers(fn: DecoratorDefersFn): void {
	decoratorDefersFn = fn;
}

export function callApplyDecoratedStmt(ctx: CheckerContext, stmt: Node, after: Node[]): Node {
	return applyDecoratedStmtFn(ctx, stmt, after);
}

export function registerApplyDecoratedStmt(fn: ApplyDecoratedStmtFn): void {
	applyDecoratedStmtFn = fn;
}

export function callDemandReturn(ctx: CheckerContext, sym: Symbol, read: Node): void {
	demandReturnType(ctx, sym, read);
}

export function callDemandBinding(ctx: CheckerContext, sym: Symbol, read: Node): void {
	demandBindingType(ctx, sym, read);
}

export function callReadonlyFieldWrite(ctx: CheckerContext, target: Node): void {
	reportReadonlyField(ctx, target);
}

export function callDemandField(ctx: CheckerContext, owner: Symbol, name: string, isStatic: boolean, read: Node): void {
	demandFieldType(ctx, owner, name, isStatic, read);
}

export function callSelfReadType(ctx: CheckerContext, callee: Node): Type | null {
	return selfReadType(ctx, callee);
}

export function callUndefinedVariableMessage(ctx: CheckerContext, name: string): string {
	return undefinedVariableMessage(ctx, name);
}

export function callTypeInstanceHooks(instType: Type, ctx: CheckerContext, line: int32, col: int32): void {
	instantiateHooksInType(instType, ctx, makeLoc(line, col), 0);
}

export function callGenericTypeHook(ctx: CheckerContext, hookSym: Symbol, receiver: Type, hook: string, at: SourceLocation): void {
	bindGenericTypeHook(ctx, hookSym, receiver, hook, at);
}

let _boundModuleFn: (modulePath: string) => CheckerContext | null = (modulePath: string): CheckerContext | null => null;

export function registerBoundModuleFn(fn: (modulePath: string) => CheckerContext | null): void {
	_boundModuleFn = fn;
}

export function boundModuleCtx(modulePath: string): CheckerContext | null {
	if (isEngineCheckMode()) return null;
	const bound = _boundModuleFn(modulePath);
	return bound != null && bound.modulePath == modulePath ? bound : null;
}
