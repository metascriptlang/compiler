import { Node, NodeKind, bindSym, createNodeAt } from "std/meta";
import { boundTarget, boundGeneric } from "./helper";
import { relayFar } from "./relay";

export function local(value: int32): int32 { return value + 1; }

function callOf(bound: Node | null, where: string, at: Node, args: Node[]): Node {
	if (bound == null) throw new Error(`bindSym in ${where} answered null`);
	return createNodeAt(NodeKind.CallExpr, { callee: bound!, arguments: args, isDirectCall: false, resolvedOverloadIdx: -1 }, at.location);
}

function callLocal(value: Node): Node {
	return createNodeAt(NodeKind.CallExpr, { callee: bindSym("local")!, arguments: [value], isDirectCall: false, resolvedOverloadIdx: -1 }, value.location);
}

function describe(): string { return bindSym("local") == null ? "null" : "found"; }
function twoDeep(): string { return describe(); }

export macro viaHelper(at: Node): Node { return callOf(boundTarget(), "a helper of another module", at, []); }
export macro viaGeneric(at: Node): Node { return callOf(boundGeneric<int32>(1), "a generic helper", at, []); }
export macro viaRelay(at: Node): Node { return callOf(relayFar(), "a helper two modules away", at, []); }
export macro viaLocal(value: Node): Node { return callLocal(value); }
export macro probeTwoDeep(at: Node): Node {
	return createNodeAt(NodeKind.StringLiteral, { value: twoDeep() }, at.location);
}
