import { Node, NodeKind, DeclKind } from "std/meta";

macro pair(): Node {
	return {
		kind: NodeKind.SpliceMany,
		line: 0, column: 0,
		spliceNodes: [
			{ kind: NodeKind.VariableDecl, line: 0, column: 0, declName: "a", declType: "int32",
			  initializer: { kind: NodeKind.NumberLiteral, line: 0, column: 0, value: 1, isFloat: false },
			  declKind: DeclKind.Const, nameLocation: { line: 0, column: 0 } },
			{ kind: NodeKind.VariableDecl, line: 0, column: 0, declName: "b", declType: "int32",
			  initializer: { kind: NodeKind.NumberLiteral, line: 0, column: 0, value: 2, isFloat: false },
			  declKind: DeclKind.Const, nameLocation: { line: 0, column: 0 } },
		],
	};
}

macro announce(): Node {
	return {
		kind: NodeKind.SpliceMany,
		line: 0, column: 0,
		spliceNodes: [{
			kind: NodeKind.ExprStmt, line: 0, column: 0,
			expr: {
				kind: NodeKind.CallExpr, line: 0, column: 0,
				callee: { kind: NodeKind.MemberExpr, line: 0, column: 0,
					object: { kind: NodeKind.Identifier, line: 0, column: 0, name: "console" }, property: "log" },
				arguments: [{ kind: NodeKind.StringLiteral, line: 0, column: 0, value: "placed top" }],
			},
		}],
	};
}

pair();
@announce();

@wasm
export function sum(): int32 {
	return a + b;
}
