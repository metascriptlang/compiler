import { Node, NodeKind, DeclKind, stringValue } from "std/meta";

export macro declareText(name: Node, text: Node): Node {
	return {
		kind: NodeKind.SpliceMany,
		line: 0,
		column: 0,
		spliceNodes: [{
			kind: NodeKind.VariableDecl,
			line: name.line,
			column: name.column,
			declName: stringValue(name),
			declType: "string",
			initializer: { kind: NodeKind.StringLiteral, line: text.line, column: text.column, value: stringValue(text) },
			declKind: DeclKind.Const,
			nameLocation: { line: name.line, column: name.column },
		}],
	};
}
