import "../../parser/statements/core";
import { ModuleGraph } from "../../module/graph";
import { compileProjectToCWithStd, compileProjectToJSWithStd } from "../helpers";
import { resetBuildState } from "../../compiler/buildSession";
import { checkModuleGraph } from "../../checker/orchestrator";
import { moduleItemPaths, Severity } from "../../checker/context";
import { MapEntry, createMapProvider, loadModuleGraph } from "../../module/loader";
import { lookupModuleCtx, lookupModuleProgram } from "../../checker/instantiate";
import { Node, NodeKind, ProgramData, Symbol } from "../../ast/node";
import { forEachChild } from "../../ast/visitor";
import { hasSymbolKey, lookupSymbol, symbolKey } from "../../checker/symbol";
import { ctorRoutineOf, ctorSignaturesOf, ctorVariantIndex, signatureRoutine } from "../../checker/ctorRoutine";

const HOME = `export function tag(this s: string | number): string { return "home"; }
export class Q {
	t: string = "";
	constructor(x: number);
	constructor(x: string);
	constructor(x: number | string) { this.t = x.tag(); }
}`;
const EXT = `export function tag(this s: string): string { return "caller"; }`;
const USE = `import { Q } from "./home";
import { tag } from "./ext";
export function make(): string { return new Q("s").t + new Q(1).t + "s".tag(); }`;

function checkProject(files: string[][], entry: string): ModuleGraph {
	resetBuildState();
	const entries: MapEntry[] = [];
	for (const f of files) entries.push({ entryPath: `/variantHome/${f[0]}.ms`, entrySource: f[1] });
	const graph = loadModuleGraph(`/variantHome/${entry}.ms`, createMapProvider(entries));
	if (!(graph.errors.length == 0)) throw new Error(graph.errors.join("; "));
	checkModuleGraph(graph, "");
	for (const f of files) {
		const ctx = lookupModuleCtx(graph.dispatchRegistry.instantiation, `/variantHome/${f[0]}.ms`);
		if (!(ctx != null)) throw new Error(`${f[0]} has no checked context`);
		for (const error of ctx!.errors) {
			if (error.severity == Severity.Error) throw new Error(`${f[0]}: ${error.message}`);
		}
	}
	return graph;
}

function homeClass(graph: ModuleGraph): Symbol {
	const ctx = lookupModuleCtx(graph.dispatchRegistry.instantiation, "/variantHome/home.ms");
	const owner = lookupSymbol(ctx!.table, "Q");
	if (!(owner != null)) throw new Error("variant home: owner != null");
	return owner!;
}

function newSites(graph: ModuleGraph, path: string): Symbol[] {
	const out: Symbol[] = [];
	const walk = (n: Node): void => {
		if (n.kind == NodeKind.NewExpr && n.resolvedSym != null) out.push(n.resolvedSym);
		forEachChild(n, walk);
	};
	for (const stmt of (lookupModuleProgram(graph.dispatchRegistry.instantiation, path)!.data as ProgramData).programStmts) walk(stmt);
	return out;
}

function assertVariantsAtHome(graph: ModuleGraph): Symbol[] {
	const owner = homeClass(graph);
	const impl = ctorRoutineOf(owner)!;
	const sigs = ctorSignaturesOf(impl);
	if (!(sigs.length == 2)) throw new Error("variant home: sigs.length == 2");
	const variants: Symbol[] = [];
	const keys: string[] = [symbolKey(impl)];
	for (const sig of sigs) keys.push(symbolKey(sig));
	for (const sig of sigs) {
		const variant = signatureRoutine(sig);
		if (!(variant != null && variant != impl)) throw new Error("a signature has no variant");
		if (!(ctorVariantIndex(variant) >= 0)) throw new Error("variant home: ctorVariantIndex(variant) >= 0");
		if (!(moduleItemPaths()[variant!.itemModule] == "/variantHome/home.ms")) throw new Error(`variant minted by ${moduleItemPaths()[variant!.itemModule]}`);
		if (!(hasSymbolKey(variant!))) throw new Error("variant home: hasSymbolKey(variant!)");
		if (!(!keys.includes(symbolKey(variant!)))) throw new Error(`variant key ${symbolKey(variant!)} equals another symbol's`);
		keys.push(symbolKey(variant!));
		variants.push(variant!);
	}
	return variants;
}

test "constructor variant home: a class module mints every variant before any caller exists" {
	const graph = checkProject([["home", HOME + "\nexport const unused = 0;"], ["main", `import { unused } from "./home";\nconsole.log(unused);`]], "main");
	assertVariantsAtHome(graph);
}

test "constructor variant home: two callers run the one routine, whichever is checked first" {
	let graph = checkProject([["home", HOME], ["ext", EXT], ["a", USE], ["b", USE], ["main", `import { make as a } from "./a";\nimport { make as b } from "./b";\nconsole.log(a(), b());`]], "main");
	const variants = assertVariantsAtHome(graph);
	for (const caller of ["a", "b"]) {
		const sites = newSites(graph, `/variantHome/${caller}.ms`);
		assert sites.length == 2;
		assert sites[0] == variants[1] && sites[1] == variants[0], `${caller} runs another routine`;
	}
	graph = checkProject([["home", HOME], ["ext", EXT], ["a", USE], ["b", USE], ["main", `import { make as b } from "./b";\nimport { make as a } from "./a";\nconsole.log(b(), a());`]], "main");
	const swapped = assertVariantsAtHome(graph);
	for (const caller of ["a", "b"]) {
		const sites = newSites(graph, `/variantHome/${caller}.ms`);
		assert sites[0] == swapped[1] && sites[1] == swapped[0], `${caller} runs another routine after the swap`;
	}
}

test "constructor variant home: a module of an import cycle reads the variants the home mints" {
	const cyclicHome = `import { make } from "./use";
${HOME}
export function again(): string { return make() + new Q("z").t; }`;
	const cyclicUse = `import { Q } from "./home";
import { tag } from "./ext";
export function make(): string { return new Q("s").t + new Q(1).t + "s".tag(); }
export const top = new Q("top").t;`;
	const graph = checkProject([["home", cyclicHome], ["ext", EXT], ["use", cyclicUse]], "home");
	const variants = assertVariantsAtHome(graph);
	const sites = newSites(graph, "/variantHome/use.ms");
	assert sites.length == 3;
	assert sites[0] == variants[1] && sites[1] == variants[0] && sites[2] == variants[1], "a cycle caller runs another routine";
}

test "constructor variant home: a @comptime function builds a prelude class and an overloaded user class on both backends" {
	const entries: MapEntry[] = [
		{ entryPath: "test/lib.ms", entrySource: "export class Q {\n\tt: string = \"\";\n\tconstructor(x: number);\n\tconstructor(x: string);\n\tconstructor(x: number | string) { this.t = `${x}`; }\n}" },
		{ entryPath: "test/main.ms", entrySource: "import { Q } from \"./lib\";\n@comptime function check(): number {\n\tif (new Q(1).t != \"1\" || new Q(\"s\").t != \"s\") throw new Error(\"variant wrong\");\n\treturn 1;\n}\nconsole.log(check());\n" },
	];
	for (const out of [compileProjectToCWithStd(entries, "test/main.ms"), compileProjectToJSWithStd(entries, "test/main.ms")]) {
		assert out.indexOf("ERROR", 0) < 0, out;
	}
}
