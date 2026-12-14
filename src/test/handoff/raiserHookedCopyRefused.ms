import { compileToC } from "../helpers";
import { resetBuildState } from "../../compiler/buildSession";
import { parseSource } from "../../parser/statements/validation";
import { hasErrors, CheckerContext, Severity, ExportRegistry } from "../../checker/context";
import { checkProgramWithRegistry, preludeContextFor } from "../../checker/checkPass";
import { expandMacros } from "../../compiler/meta/expand";
import { evaluateComptimeBlocks } from "../../compiler/meta/comptime";
import { lowerForRaiser } from "../../codegen/raiser/rgen";
import { ModuleGraph, Module } from "../../module/graph";
import { createDefineTable } from "../../compiler/defines";

const UNION = `struct A { kind: "a"; s: string; }
struct B { kind: "b"; v: int32[]; }
type U = A | B;
struct Holder { u: U; n: int32; }
function onDestroy(this u: U): void { }
function describe(u: U): string { return u.kind == "a" ? "a:" + u.s : "b:" + u.v.length.toString(); }
`;

const UNION_ARRAY = `const xs: U[] = [{ kind: "a", s: "x".repeat(3) } as A, { kind: "b", v: [1, 2, 3] } as B];\n`;

function raiserAnalyzedErrors(source: string): string {
	resetBuildState();
	const pr = parseSource(source, createDefineTable());
	if (!pr.ok) return "parse failed: " + pr.error;
	const ctx: CheckerContext = checkProgramWithRegistry(pr.value, null as unknown as ExportRegistry, null as unknown as ModuleGraph, null as unknown as Module, preludeContextFor("", ".rms", createDefineTable()));
	if (!hasErrors(ctx)) lowerForRaiser(evaluateComptimeBlocks(expandMacros(pr.value, ctx)), ctx);
	let text = "";
	for (const e of ctx.errors) {
		if (e.severity == Severity.Error) text = text + e.message + "\n";
	}
	return text;
}

function refusedOnCAndRaiser(source: string, needle: string): string {
	const c = compileToC(source);
	if (c.ok || !c.error.includes(needle)) return "C: " + (c.ok ? "accepted" : c.error);
	const raiser = raiserAnalyzedErrors(source);
	if (!raiser.includes(needle)) return "Raiser: " + (raiser == "" ? "accepted" : raiser);
	return "";
}

test "a union that declares onDestroy and no onCopy is refused when a copy of it is bound" {
	assert refusedOnCAndRaiser(UNION + UNION_ARRAY + "const copy = xs[0];\nconsole.log(describe(copy));", "cannot copy 'xs[0]': 'A | B' declares onDestroy and no onCopy") == "";
}

test "that union is refused when a copy of it fills a field of a literal" {
	assert refusedOnCAndRaiser(UNION + UNION_ARRAY + "const h: Holder = { u: xs[0], n: 2 };\nconsole.log(describe(h.u));", "cannot copy 'xs[0]': 'A | B' declares onDestroy and no onCopy") == "";
}

test "that union is refused when a copy of it is stored through a field" {
	assert refusedOnCAndRaiser(UNION + UNION_ARRAY + "let h: Holder = { u: xs[1], n: 2 };\nh.u = xs[0];\nconsole.log(describe(h.u));", "cannot copy 'xs[0]': 'A | B' declares onDestroy and no onCopy") == "";
}

test "a plain struct that declares onDestroy and no onCopy is refused when a copy of it is bound" {
	const src = "struct Fd { n: int32; }\nfunction onDestroy(this f: Fd): void { console.log(`close ${f.n}`); }\nconst a: Fd = { n: 1 };\nconst b = a;\nconsole.log(`${a.n} ${b.n}`);";
	assert refusedOnCAndRaiser(src, "cannot copy 'a': 'Fd' declares onDestroy and no onCopy") == "";
}

test "the same union is accepted on C and the Raiser where each use is its last" {
	const src = UNION + "function make(): U { return { kind: \"b\", v: [1, 2, 3] } as B; }\nfunction run(): void {\nconst u = make();\nconst h: Holder = { u: u, n: 2 };\nconsole.log(describe(h.u));\n}\nrun();";
	const c = compileToC(src);
	assert c.ok, c.ok ? "" : c.error;
	assert raiserAnalyzedErrors(src) == "";
}
