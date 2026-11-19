// note: a macro body calls a method of a generic class instance that a helper built, and builds a generic class whose constructor builds two instances of another; each instance's declaration is made while the helper or the class is compiled into the macro engine and is read again when its method is demanded. Same output on every lane.
// @stdout: helper=6 nested=14
// @exit: 0
import { Node, NodeKind } from "std/meta";
import { boxOf, Pair } from "./lib";

macro helper(at: Node): Node {
	const box = boxOf(3);
	return { kind: NodeKind.StringLiteral, line: at.line, column: at.column, value: "helper=" + box.twice().toString() };
}

macro nested(at: Node): Node {
	return { kind: NodeKind.StringLiteral, line: at.line, column: at.column, value: "nested=" + new Pair<int32, string>(3).sum().toString() };
}

console.log(helper(0), nested(0));
