// Handoff tier: the checker's macro expansion and the meta frame stack it keeps.
// Siblings: macroExpansionBoundary.ms, hostCallbackBeforeBody.ms.
import { compileToCWithStd } from "../helpers";
import { activeMetaCtx } from "../../compiler/meta/callbacks";
import { compileHostRoutines } from "../../compiler/meta/hostTable";
import { createCheckSession } from "../../checker/orchestrator";
import { storeHostIn, HostCapability, RaiserHostFn } from "../../raiser/hostRegistry";
import { RaiserValue } from "../../raiser/value";
import { HostCall } from "../../raiser/vm";

const THROWN = "internal: test host call refused";

function compileMacroWithThrowingHost(): string {
	const routines = compileHostRoutines(null);
	const refuse: RaiserHostFn = (call: HostCall, args: RaiserValue[]): RaiserValue => { throw new Error(THROWN); };
	storeHostIn(routines, "std/core/string/caseText.trim", refuse, HostCapability.Pure, true);
	const result = compileToCWithStd(`
import { Node, NodeKind } from "std/meta";

export macro trimmed(node: Node): Node {
	const v = "  a  ".trim();
	return { kind: NodeKind.StringLiteral, line: node.line, column: node.column, value: v };
}

console.log(trimmed(0));
`, createCheckSession(false, routines));
	return result.ok ? "" : result.error;
}

test "a macro whose host call throws leaves no active meta frame" {
	const reported = compileMacroWithThrowingHost();
	assert reported.contains(`Macro 'trimmed' stopped the compiler: ${THROWN}`), `the host throw was not reported at the macro call: '${reported}'`;
	assert activeMetaCtx() == null, "the expansion's meta frame survived the throw";
}
