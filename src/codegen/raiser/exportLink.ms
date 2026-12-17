import { Node, NodeKind, Symbol, SymbolKind, SymbolFlag } from "../../ast/node";
import { forEachChild } from "../../ast/visitor";
import { sameType } from "../../checker/compat";
import { typeDisplayName } from "../../checker/types";
import { isProgramModule } from "./nativeBridge";
import { hostSignatureText } from "./expressions";
import { CheckerError, Severity } from "../../checker/context";

function isLinkable(sym: Symbol): boolean {
	return sym.symbolKind == SymbolKind.Function || sym.symbolKind == SymbolKind.Variable;
}

// The symbol an extern of the program names: its `from` name, else its own.
function externLinkName(sym: Symbol, stdPath: string): string {
	if (!isLinkable(sym) || !sym.symFlags.has(SymbolFlag.ImportC) || !isProgramModule(sym.modulePath, stdPath)) return "";
	return sym.nativeName != "" ? sym.nativeName : sym.name;
}

function isDefinition(sym: Symbol): boolean {
	return sym.exportName != "" && isLinkable(sym) && !sym.symFlags.has(SymbolFlag.ImportC);
}

function collectDeclarations(node: Node, defs: HashMap<string, Symbol>, externNames: HashSet<string>, stdPath: string): void {
	if ((node.kind == NodeKind.FunctionDecl || node.kind == NodeKind.VariableDecl || node.kind == NodeKind.ExternDecl) && node.resolvedSym != null) {
		if (isDefinition(node.resolvedSym)) defs.set(node.resolvedSym.exportName, node.resolvedSym);
		else if (externLinkName(node.resolvedSym, stdPath) != "") externNames.add(externLinkName(node.resolvedSym, stdPath));
		return;
	}
	if (node.kind == NodeKind.Program || node.kind == NodeKind.ExportDecl || node.kind == NodeKind.DecoratedDecl) forEachChild(node, (child: Node): void => { collectDeclarations(child, defs, externNames, stdPath); });
}

function typeText(sym: Symbol): string {
	return sym.symbolKind == SymbolKind.Function ? hostSignatureText(sym.symbolType) : typeDisplayName(sym.symbolType);
}

function mismatch(extern: Symbol, def: Symbol): string {
	return `extern '${extern.name}' is declared ${typeText(extern)} but the definition exported under that name, '${def.name}' in ${def.modulePath}, is ${typeText(def)}`;
}

function bind(node: Node, defs: HashMap<string, Symbol>, refused: HashSet<Symbol>, errors: CheckerError[], stdPath: string): void {
	const sym = node.resolvedSym;
	if (sym != null && (node.kind == NodeKind.Identifier || node.kind == NodeKind.MemberExpr) && externLinkName(sym, stdPath) != "") {
		const def = defs.get(externLinkName(sym, stdPath));
		if (def != null && def.symbolKind == sym.symbolKind) {
			if (sameType(sym.symbolType, def.symbolType)) node.resolvedSym = def;
			else if (!refused.has(sym)) {
				refused.add(sym);
				errors.push({ message: `[${sym.modulePath}] ${mismatch(sym, def)}`, line: node.location.line, column: node.location.column, endLine: 0, endColumn: 0, fatal: true, severity: Severity.Error, tags: 0 });
			}
		}
	}
	forEachChild(node, (child: Node): void => { bind(child, defs, refused, errors, stdPath); });
}

// The C link joins an extern to the program's own definition exported under the same symbol name; the Raiser has no
// linker, so the join is made here, before any body compiles: a name some module exports is that definition, and any
// other extern stays a call into native code through its bridge. An extern whose type differs from its definition is
// refused, the way a C compile refuses two declarations of one symbol.
export function linkExternsToExports(programs: Node[], stdPath: string): CheckerError[] {
	const errors: CheckerError[] = [];
	const defs = new HashMap<string, Symbol>();
	const externNames = new HashSet<string>();
	for (const program of programs) collectDeclarations(program, defs, externNames, stdPath);
	let joined = false;
	for (const name of externNames) if (defs.has(name)) joined = true;
	if (!joined) return errors;
	const refused = new HashSet<Symbol>();
	for (const program of programs) bind(program, defs, refused, errors, stdPath);
	return errors;
}
