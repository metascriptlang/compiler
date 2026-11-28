// JavaScript Codegen — Statement Emitters

import {
	Node, NodeKind, DeclKind, TypeKind,
	VariableDeclData, IfStmtData, WhileStmtData, DoWhileStmtData,
	ExprStmtData, ReturnStmtData, BreakStmtData, ContinueStmtData,
	SwitchStmtData, SwitchCaseData, ThrowStmtData, TryCatchStmtData,
	ForStmtData, ForOfStmtData, MacroInvocationData, StringLiteralData,
	AssertStmtData, BlockStmtData, UnreachableStmtData, isEmptyBlock, Type, Symbol,
} from "../../ast/node";
import { runtimeRef } from "../../transform/util";
import { emit, emitNode, emitIndent, emitNewline, emitLine, JSGenerator, emitBlockInline, emitBlockOrStmt, escapeJSString, declareBinding } from "./emit";
import { safeJsName, jsSymbolName } from "./expressions";
import { emitCopyOnRead, jsDefaultValue } from "./valueCopy";
import { expandDeclPattern } from "../../checker/decoratorHelpers";
import { hasFlag, isCursorSym, SymbolFlag } from "../../checker/symbol";

// A failing assert must abandon the rest of its test body — the C harness does
// this with `goto` after setting msErr, so the JS side throws and lets the
// generated runner catch per test. Outside a test build there is no harness to
// report to, so the throw is the report.
export function emitAssertStmt(gen: JSGenerator, node: Node): void {
	const d = node.data as AssertStmtData;
	emitIndent(gen);
	emit(gen, "if (!(");
	emitNode(gen, d.assertExpr);
	emit(gen, ")) { ");
	if (gen.isTestBuild) {
		emit(gen, "__msAssertFail(");
		if (d.assertMessageExpr != null) {
			emitNode(gen, d.assertMessageExpr);
		} else {
			const raw = d.assertMessage.length > 0 ? d.assertMessage : d.assertSource;
			emit(gen, `"${escapeJSString(raw)}"`);
		}
		emit(gen, `, "${escapeJSString(gen.currentModulePath)}", ${node.location.line.toString()});`);
	} else {
		emit(gen, "throw new globalThis.Error(\"assert failed: ");
		const raw = d.assertMessage.length > 0 ? d.assertMessage : d.assertSource;
		emit(gen, `${escapeJSString(raw)}");`);
	}
	emit(gen, " }\n");
}


function emitDefaultInit(gen: JSGenerator, t: Type): void {
	const v = jsDefaultValue(t);
	if (v != "") emit(gen, " = " + v);
}

// ===== Variable Declaration =====

// Emit a variable declaration without trailing ;\n or indent.
// Used by emitVariableDecl (full statement) and emitForStmt (inline init).
export function declaredVariable(sym: Symbol | null, kind: DeclKind, name: string): string {
	const declPattern = sym != null ? sym.codegenDecl : "";
	if (declPattern == "") return (kind == DeclKind.Const ? "const " : kind == DeclKind.Var ? "var " : "let ") + name;
	const decl = expandDeclPattern(declPattern, ["", name]);
	if (!decl.ok) throw new Error(`internal: the @codegenDecl of '${name}' reached JS codegen unchecked: ${decl.error}`);
	return decl.value;
}

function emitVariableDeclCore(gen: JSGenerator, node: Node): void {
	const d = node.data as VariableDeclData;
	emit(gen, declaredVariable(node.resolvedSym, d.declKind, jsSymbolName(gen, node.resolvedSym, d.declName)));
	emitVariableInit(gen, node);
}

function emitVariableBinding(gen: JSGenerator, node: Node): void {
	emit(gen, jsSymbolName(gen, node.resolvedSym, (node.data as VariableDeclData).declName));
	emitVariableInit(gen, node);
}

function emitVariableInit(gen: JSGenerator, node: Node): void {
	const d = node.data as VariableDeclData;
	if (d.initializer != null) {
		emit(gen, " = ");
		if (isCursorSym(node.resolvedSym)) emitNode(gen, d.initializer);
		else emitCopyOnRead(gen, d.initializer);
	} else {
		let declType = node.nodeType;
		if (declType == null && node.resolvedSym != null) declType = node.resolvedSym.symbolType;
		if (declType != null) emitDefaultInit(gen, declType);
	}
}

// Storage hoisted to the module, initializer left where it was written — the
// same split the C backend makes. Reads already resolve to the module-scope name
// (jsSymbolName routes a global through mangledGlobalName), so only the
// placement and the run-once guard are emitted here.
function emitStaticStorageDecl(gen: JSGenerator, node: Node): void {
	const d = node.data as VariableDeclData;
	const slot = jsSymbolName(gen, node.resolvedSym, d.declName);
	gen.staticSlots.push("let " + slot + ";\n");
	if (d.initializer == null) return;
	if (d.declKind != DeclKind.Const) {
		emitIndent(gen);
		emit(gen, slot + " = ");
		emitCopyOnRead(gen, d.initializer);
		emit(gen, ";\n");
		return;
	}
	const guard = slot + "__once";
	gen.staticSlots.push("let " + guard + " = false;\n");
	emitIndent(gen);
	emit(gen, "if (!" + guard + ") { " + guard + " = true; " + slot + " = ");
	emitNode(gen, d.initializer);
	emit(gen, "; }\n");
}

export function emitModuleStorageDecl(gen: JSGenerator, node: Node): void {
	if (node.resolvedSym != null && hasFlag(node.resolvedSym, SymbolFlag.ComptimeNodeAlias)) return;
	gen.staticSlots.push(declaredVariable(node.resolvedSym, DeclKind.Let, jsSymbolName(gen, node.resolvedSym, (node.data as VariableDeclData).declName)) + ";\n");
	emitIndent(gen);
	emitVariableBinding(gen, node);
	emit(gen, ";\n");
}

export function emitVariableDecl(gen: JSGenerator, node: Node): void {
	if (node.resolvedSym != null && hasFlag(node.resolvedSym, SymbolFlag.ComptimeNodeAlias)) return;
	if (node.resolvedSym != null && hasFlag(node.resolvedSym, SymbolFlag.StaticLocal)) {
		emitStaticStorageDecl(gen, node);
		return;
	}
	declareBinding(gen, jsSymbolName(gen, node.resolvedSym, (node.data as VariableDeclData).declName));
	emitIndent(gen);
	emitVariableDeclCore(gen, node);
	emit(gen, ";\n");
}

// ===== If Statement =====

function emitIfStmtInner(gen: JSGenerator, node: Node, withIndent: boolean): void {
	const d = node.data as IfStmtData;
	if (withIndent) emitIndent(gen);
	emit(gen, "if (");
	emitNode(gen, d.condition);
	emit(gen, ") ");
	emitBlockOrStmt(gen, d.consequent);
	if (!isEmptyBlock(d.alternate)) {
		emit(gen, " else ");
		if (d.alternate.kind == NodeKind.IfStmt) {
			emitIfStmtInner(gen, d.alternate, false);
		} else {
			emitBlockOrStmt(gen, d.alternate);
			emitNewline(gen);
		}
	} else {
		emitNewline(gen);
	}
}

export function emitIfStmt(gen: JSGenerator, node: Node): void {
	emitIfStmtInner(gen, node, true);
}

// ===== While Statement =====

export function emitWhileStmt(gen: JSGenerator, node: Node): void {
	const d = node.data as WhileStmtData;
	emitIndent(gen);
	if (d.whileLabel != "") {
		emit(gen, d.whileLabel);
		emit(gen, ": ");
	}
	emit(gen, "while (");
	emitNode(gen, d.whileCondition);
	emit(gen, ") ");
	emitBlockOrStmt(gen, d.whileBody);
	emitNewline(gen);
}

// ===== Do-While Statement =====

export function emitDoWhileStmt(gen: JSGenerator, node: Node): void {
	const d = node.data as DoWhileStmtData;
	emitIndent(gen);
	if (d.dwLabel != "") {
		emit(gen, d.dwLabel);
		emit(gen, ": ");
	}
	emit(gen, "do ");
	emitBlockOrStmt(gen, d.doBody);
	emit(gen, " while (");
	emitNode(gen, d.doCondition);
	emit(gen, ");\n");
}

// ===== Block Statement =====

export function emitBlockStmt(gen: JSGenerator, node: Node): void {
	emitIndent(gen);
	emitBlockInline(gen, node);
	emitNewline(gen);
}

// ===== Expression Statement =====

export function emitExprStmt(gen: JSGenerator, node: Node): void {
	const d = node.data as ExprStmtData;
	// @emit: raw JS injection (reference emit generation parity)
	if (d.expr.kind == NodeKind.MacroInvocation) {
		const mi = d.expr.data as MacroInvocationData;
		if (mi.macroName == "emit" && mi.macroArgs.length > 0) {
			emitIndent(gen);
			for (const arg of mi.macroArgs) {
				if (arg.kind == NodeKind.StringLiteral) {
					emit(gen, (arg.data as StringLiteralData).value);
				} else {
					// reference parity: gen(p, it, r) for symbols and expressions
					emitNode(gen, arg);
				}
			}
			emit(gen, "\n");
		}
		return;
	}
	emitIndent(gen);
	emitNode(gen, d.expr);
	emit(gen, ";\n");
}

// ===== Return Statement =====

export function emitReturnStmt(gen: JSGenerator, node: Node): void {
	const d = node.data as ReturnStmtData;
	emitIndent(gen);
	if (d.argument != null) {
		emit(gen, "return ");
		emitCopyOnRead(gen, d.argument);
		emit(gen, ";\n");
	} else {
		emit(gen, "return;\n");
	}
}

// ===== Break Statement =====

export function emitBreakStmt(gen: JSGenerator, node: Node): void {
	const d = node.data as BreakStmtData;
	emitIndent(gen);
	if (d.breakLabel != "") {
		emit(gen, "break ");
		emit(gen, d.breakLabel);
		emit(gen, ";\n");
	} else {
		emit(gen, "break;\n");
	}
}

// ===== Continue Statement =====

export function emitContinueStmt(gen: JSGenerator, node: Node): void {
	const d = node.data as ContinueStmtData;
	emitIndent(gen);
	if (d.continueLabel != "") {
		emit(gen, "continue ");
		emit(gen, d.continueLabel);
		emit(gen, ";\n");
	} else {
		emit(gen, "continue;\n");
	}
}

// ===== Switch Statement =====

export function emitSwitchStmt(gen: JSGenerator, node: Node): void {
	const d = node.data as SwitchStmtData;
	emitIndent(gen);
	emit(gen, "switch (");
	emitNode(gen, d.switchDisc);
	emit(gen, ") {\n");
	for (const sc of d.switchCases) {
		emitSwitchCase(gen, sc);
	}
	emitIndent(gen);
	emit(gen, "}\n");
}

export function emitSwitchCase(gen: JSGenerator, node: Node): void {
	const d = node.data as SwitchCaseData;
	if (d.isDefault) {
		emitIndent(gen);
		emit(gen, "  default:\n");
	} else {
		for (const test of d.caseTests) {
			emitIndent(gen);
			emit(gen, "  case ");
			emitNode(gen, test);
			emit(gen, ":\n");
		}
	}
	gen.indentLevel = gen.indentLevel + 2;
	for (const stmt of d.caseStmts) {
		emitNode(gen, stmt);
	}
	emitIndent(gen);
	emit(gen, "break;\n");
	gen.indentLevel = gen.indentLevel - 2;
}

// ===== Throw Statement =====

export function emitThrowStmt(gen: JSGenerator, node: Node): void {
	const d = node.data as ThrowStmtData;
	emitIndent(gen);
	const argType = d.throwArg.nodeType;
	if (argType != null && argType.kind == TypeKind.String) {
		emit(gen, "throw new globalThis.Error(");
		emitNode(gen, d.throwArg);
		emit(gen, ");\n");
		return;
	}
	emit(gen, "throw ");
	emitNode(gen, d.throwArg);
	emit(gen, ";\n");
}

// ===== Try-Catch Statement =====

export function emitTryCatchStmt(gen: JSGenerator, node: Node): void {
	const d = node.data as TryCatchStmtData;
	emitIndent(gen);
	emit(gen, "try ");
	emitBlockOrStmt(gen, d.tryBody);
	if (d.hasCatchClause) {
		const caught = d.catchName != "" ? safeJsName(d.catchName) : "msCaught";
		emit(gen, " catch (" + caught + ") {\n");
		gen.indentLevel = gen.indentLevel + 1;
		emitIndent(gen);
		emit(gen, "if (" + caught + " && " + caught + ".msDefect) throw " + caught + ";\n");
		if (d.catchBody.kind == NodeKind.BlockStmt) {
			for (const stmt of (d.catchBody.data as BlockStmtData).statements) emitNode(gen, stmt);
		} else {
			emitNode(gen, d.catchBody);
		}
		gen.indentLevel = gen.indentLevel - 1;
		emitIndent(gen);
		emit(gen, "}");
	}
	if (d.finallyBody != null) {
		emit(gen, " finally ");
		emitBlockOrStmt(gen, d.finallyBody);
	}
	emitNewline(gen);
}

// ===== For Statement (fallback if not lowered) =====

export function emitForStmt(gen: JSGenerator, node: Node): void {
	const d = node.data as ForStmtData;
	emitIndent(gen);
	if (d.forLabel != "") {
		emit(gen, d.forLabel);
		emit(gen, ": ");
	}
	emit(gen, "for (");
	if (d.forInit != null && d.forInit.kind == NodeKind.VariableDecl) {
		emitVariableDeclCore(gen, d.forInit);
	} else if (d.forInit != null && d.forInit.kind == NodeKind.ExprStmt) {
		// Unwrap ExprStmt to avoid trailing ;\n
		emitNode(gen, (d.forInit.data as ExprStmtData).expr);
	} else if (d.forInit != null) {
		emitNode(gen, d.forInit);
	}
	emit(gen, "; ");
	if (d.forCondition != null) emitNode(gen, d.forCondition);
	emit(gen, "; ");
	if (d.forUpdate != null) emitNode(gen, d.forUpdate);
	emit(gen, ") ");
	emitBlockOrStmt(gen, d.forBody);
	emitNewline(gen);
}

// ===== For-Of Statement (fallback if not lowered) =====

export function emitForOfStmt(gen: JSGenerator, node: Node): void {
	const d = node.data as ForOfStmtData;
	emitIndent(gen);
	if (d.forOfLabel != "") {
		emit(gen, d.forOfLabel);
		emit(gen, ": ");
	}
	if (d.forOfIsConst) {
		emit(gen, "for (const ");
	} else {
		emit(gen, "for (let ");
	}
	emit(gen, safeJsName(d.forOfBinding));
	emit(gen, " of ");
	emitNode(gen, d.forOfIterable);
	emit(gen, ") ");
	emitBlockOrStmt(gen, d.forOfBody);
	emitNewline(gen);
}

// ===== Unreachable Statement =====

export function emitUnreachableStmt(gen: JSGenerator, node: Node): void {
	const d = node.data as UnreachableStmtData;
	emitIndent(gen);
	emitNode(gen, runtimeRef("msDefect", node.location));
	const text = d.unreachableMsg.length > 0 ? "unreachable: " + d.unreachableMsg : "unreachable";
	emit(gen, `("${escapeJSString(text)}");\n`);
}
