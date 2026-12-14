// The C `const` of a module table is decided on whichever copy of its declaration a module reads: an importer's
// extern can read the checked declaration while the defining module emits from the folded one (a module whose C
// is reused from the cache is not transformed), so both copies must give the same answer.

import { parseSource } from "../../parser/statements/validation";
import { checkProgramWithRegistry, preludeContextFor } from "../../checker/checkPass";
import { ExportRegistry } from "../../checker/context";
import { readonlyDataConstBinding } from "../../checker/constFold";
import { Node, NodeKind, ProgramData, VariableDeclData } from "../../ast/node";
import { Module, ModuleGraph } from "../../module/graph";
import { resetBuildState } from "../../compiler/buildSession";
import { lowerConstFold } from "../../transform/coercion/constantFolding";
import { createTransformContextWithChecker } from "../../transform/context";
import { createDefineTable } from "../../compiler/defines";

function decisions(source: string, name: string): string {
	resetBuildState();
	const pr = parseSource(source, createDefineTable());
	if (!pr.ok) return "parse failed";
	const cc = checkProgramWithRegistry(pr.value, null as unknown as ExportRegistry, null as unknown as ModuleGraph, null as unknown as Module, preludeContextFor("", ".cms", createDefineTable()));
	const find = (program: Node): Node | null => {
		for (const stmt of (program.data as ProgramData).programStmts) {
			if (stmt.kind == NodeKind.VariableDecl && (stmt.data as VariableDeclData).declName == name) return stmt;
		}
		return null;
	};
	const checked = find(pr.value);
	if (checked == null) return "no " + name;
	const before = readonlyDataConstBinding(checked);
	const folded = find(lowerConstFold(pr.value, createTransformContextWithChecker(cc)));
	return `${before} ${folded != null && readonlyDataConstBinding(folded)}`;
}

test "readonlyDataDecision: a table with negative literals is read-only data before and after folding" {
	const runs = decisions("struct Run { lo: uint32; delta: int32; }\nconst runs: Run[2] = [{ lo: 65, delta: 32 }, { lo: 97, delta: -32 }];", "runs");
	assert runs == "true true", runs;
	const flat = decisions("const t: int32[3] = [1, -2, ~3];", "t");
	assert flat == "true true", flat;
}

test "readonlyDataDecision: a table of plain literals is read-only data before and after folding" {
	const plain = decisions("const t: uint8[2] = [1, 2];", "t");
	assert plain == "true true", plain;
}
