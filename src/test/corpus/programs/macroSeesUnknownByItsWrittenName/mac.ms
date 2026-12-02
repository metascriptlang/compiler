import { Node, NodeKind, typeKind } from "std/meta";

export macro sig(n: Node): Node {
	const f = n.nodeType as Node;
	const p = f.typExprParams[0];
	const r = f.typExprReturn;
	const pName = p.kind === NodeKind.Identifier ? p.name : "kind " + (p.kind as int32).toString();
	const rName = r.kind === NodeKind.Identifier ? r.name : "kind " + (r.kind as int32).toString();
	const value = pName + "/" + (typeKind(p) as int32).toString() + " -> " + rName + "/" + (typeKind(r) as int32).toString();
	return { kind: NodeKind.StringLiteral, line: n.line, column: n.column, value };
}
