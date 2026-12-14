import { checkProjectDiagnostics } from "../helpers";

function count(source: string, text: string): int32 {
	let n: int32 = 0;
	for (const m of checkProjectDiagnostics([{ entryPath: "src/main.ms", entrySource: source }], "src/main.ms")) {
		if (m.indexOf(text) >= 0) n += 1;
	}
	return n;
}

const spanReturn = "cannot return Span<int16>";
const unresolved = "Unresolved type 'Foo'";

test "annotationDiagnosticOnce: a module let annotated with a function type returning Span reports once" {
	assert count("let h: (a: int16[]) => Span<int16>;\nconsole.log(\"x\");", spanReturn) == 1;
	assert count("let h: (a: int16[]) => Span<int16> = null as unknown as (a: int16[]) => Span<int16>;", spanReturn) == 2;
}

test "annotationDiagnosticOnce: a module let annotated with an unresolved type reports once" {
	assert count("let h: Foo<int16>;\nconsole.log(\"x\");", unresolved) == 1;
	assert count("let k: (a: Foo) => int32;\nconsole.log(\"x\");", unresolved) == 1;
}

test "annotationDiagnosticOnce: an alias, a parameter and a local let report once each" {
	assert count("type F = (a: int16[]) => Span<int16>;\nlet h: F;", spanReturn) == 1;
	assert count("function take(f: (a: int16[]) => Span<int16>): void {}", spanReturn) == 1;
	assert count("function f(): void { let h: (a: int16[]) => Span<int16>; }", spanReturn) == 1;
}
