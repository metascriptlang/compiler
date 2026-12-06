import { MapEntry, createMapProvider, loadModule } from "../../module/loader";
import { platform } from "std/process";
import { createModuleGraph, ErrorSeverity, ModuleGraph } from "../../module/graph";
import { createDefaultConfig, Backend } from "../../module/resolver";
import { checkModuleGraph, loadStdGlobalImportModules, loadExtraGlobalImportModules, createCheckSession, CheckSession } from "../../checker/orchestrator";
import { GcMode, sgSortRecords } from "../../checker/context";
import { hostTargetInfo } from "../../checker/types";
import { setExtraGlobalImports, setModulePasses } from "../../checker/prelude";
import { resetBuildState } from "../../compiler/buildSession";
import { resolveRuntimeDir } from "../../utils/path";
import { join } from "std/fs/path";
import { sgQueryAtPosition } from "../../checker/suggest";
import "../../codegen/raiser/eval";

const PASS_HEAD = `import { Node, NodeKind, expansionFile } from "std/meta";
import { helper } from "./helper";

export function marker(): int32 { return helper(); }
`;

function checkWithPass(passSource: string, macro: string, mainSource: string, session: CheckSession | null): ModuleGraph {
	resetBuildState();
	const entries: MapEntry[] = [
		{ entryPath: "/mp/src/pass.ms", entrySource: passSource },
		{ entryPath: "/mp/src/helper.ms", entrySource: "export function helper(): int32 { return 1; }\n" },
		{ entryPath: "/mp/src/other.ms", entrySource: "export function other(): int32 { return 2; }\n" },
		{ entryPath: "/mp/src/parts.ms", entrySource: "export function View(): number { return 1; }\n" },
		{ entryPath: "/mp/src/main.ms", entrySource: mainSource },
	];
	const provider = createMapProvider(entries);
	provider.useFileSystem = true;
	const root = resolveRuntimeDir();
	const stdPath = root != "" ? join(root, "std") : "std";
	const config = createDefaultConfig(Backend.C, stdPath);
	setExtraGlobalImports(["/mp/src/pass"], "/mp/build.ms");
	if (macro != "") setModulePasses(["/mp/src/pass"], [macro]);
	const graph = createModuleGraph();
	loadStdGlobalImportModules(graph, provider, config);
	loadExtraGlobalImportModules(graph, provider, config);
	const _loaded = loadModule(graph, "/mp/src/main.ms", provider, config, 1);
	checkModuleGraph(graph, stdPath, ".cms", platform, hostTargetInfo(), GcMode.Drc, null, session);
	setExtraGlobalImports([]);
	setModulePasses([], []);
	return graph;
}

function diagnostics(passSource: string, macro: string, mainSource: string): string[] {
	const graph = checkWithPass(passSource, macro, mainSource, null);
	const messages: string[] = [];
	for (const e of graph.errors) messages.push(e);
	for (const mod of graph.modules) {
		for (const e of mod.errors) {
			if (e.severity == ErrorSeverity.Error) messages.push(`${mod.path}: ${e.message}`);
		}
	}
	return messages;
}

function count(messages: string[], needle: string): int32 {
	let n = 0;
	for (const m of messages) {
		if (m.indexOf(needle, 0) >= 0) n = n + 1;
	}
	return n;
}

const MAIN = `import { other } from "./other";

console.log(other().toString());
`;

test "a module pass that returns the module unchanged leaves it checking clean" {
	const messages = diagnostics(PASS_HEAD + `
export macro keep(mod: Node): Node { return mod; }
`, "keep", MAIN);
	assert messages.length == 0;
}

test "a module pass runs on every module outside std and the globalImports closure, once each" {
	const messages = diagnostics(PASS_HEAD + `
export macro announce(mod: Node): Node {
	error("pass ran on " + expansionFile(), mod);
	return mod;
}
`, "announce", MAIN);
	assert count(messages, "pass ran on") == 2;
	assert count(messages, "pass ran on /mp/src/main.ms") == 1;
	assert count(messages, "pass ran on /mp/src/other.ms") == 1;
	assert count(messages, "/mp/src/helper.ms") == 0;
	assert count(messages, "/mp/src/pass.ms") == 0;
}

test "a module pass that returns something other than the module is an error naming the pass" {
	const messages = diagnostics(PASS_HEAD + `
export macro wrong(mod: Node): Node {
	return { kind: NodeKind.NumberLiteral, line: 1, column: 1, value: 1 };
}
`, "wrong", MAIN);
	assert count(messages, "module pass 'wrong' must return the module it was given (a Program)") == 2;
}

test "a module pass that drops an import is an error naming the pass" {
	const messages = diagnostics(PASS_HEAD + `
export macro dropImports(mod: Node): Node {
	let kept: Node[] = [];
	for (const s of mod.programStmts) {
		if (s.kind != NodeKind.ImportDecl) kept.push(s);
	}
	return { kind: NodeKind.Program, line: mod.line, column: mod.column, programStmts: kept };
}
`, "dropImports", MAIN);
	assert count(messages, "module pass 'dropImports' changed the imports of this module") == 1;
}

test "a modulePass naming a macro its module does not export is an error on that module" {
	const messages = diagnostics(PASS_HEAD, "missing", MAIN);
	assert count(messages, "names modulePass 'missing', but this module exports no macro 'missing'") == 1;
}

const KEEP_PASS = `import { Node, NodeKind } from "std/meta";

export macro keep(mod: Node): Node { return mod; }

export converter view(n: Node): number {
	return { kind: NodeKind.NumberLiteral, line: n.line, column: n.column, value: 7 };
}
`;

const RECORDED = `import { view } from "./pass";
import * as N from "./parts";
import { helper as h } from "./helper";
function View(): number { return 0; }
const a: number = <View/>;
const b: number = <N.View/>;
interface Point { x: number; y: number; }
enum Color { Red, Green }
class Box {
	size: number = 1;
	grow(by: number): number { return this.size + by; }
}
type Pair = { left: number, right: number };
function sum(first: number, second: number): number { return first + second; }
const p: Point = { x: 1, y: 2 };
const c = Color.Green;
for (const item of [1, 2]) { console.log(item.toString()); }
try { console.log(h().toString()); } catch (e) { console.log("caught"); }
const f = (z: number): number => z + 1;
const pair: Pair = { left: 1, right: 2 };
console.log((a + b + sum(p.x, pair.left) + new Box().grow(f(1))).toString() + c.toString());
`;

function mainRecords(macro: string, passSource: string = KEEP_PASS, mainSource: string = RECORDED): string[] {
	const session = createCheckSession(false);
	const graph = checkWithPass(passSource, macro, mainSource, session);
	const out: string[] = [];
	for (const mod of graph.modules) {
		for (const e of mod.errors) {
			if (e.severity == ErrorSeverity.Error) out.push(`error ${mod.path}: ${e.message}`);
		}
	}
	const ctx = session.checks.get("/mp/src/main.ms");
	if (ctx == null) return ["main.ms was not checked"];
	sgSortRecords(ctx.symRecords);
	for (const rec of ctx.symRecords) out.push(`${rec.line}:${rec.col}-${rec.colEnd} ${rec.name}${rec.isDecl ? " decl" : ""}`);
	return out;
}

const recorded: string[][] = [];

function recordsWithoutAndWithPass(): string[][] {
	if (recorded.length == 0) {
		recorded.push(mainRecords(""));
		recorded.push(mainRecords("keep"));
	}
	return recorded;
}

function recordsDiff(plain: string[], passed: string[]): string {
	const lost = plain.filter((r): boolean => !passed.includes(r));
	const gained = passed.filter((r): boolean => !plain.includes(r));
	return `only without the pass:\n${lost.join("\n")}\nonly with it:\n${gained.join("\n")}`;
}

function recordsOn(rows: string[], line: string): string[] {
	return rows.filter((r): boolean => r.startsWith(line));
}

test "a module pass that returns the module unchanged keeps the symbol of every JSX tag segment at its position" {
	const both = recordsWithoutAndWithPass();
	assert both[0].includes("5:20-24 View") && both[0].includes("6:20-21 N") && both[0].includes("6:22-26 View"), both[0].join("\n");
	const tagLines = ["5:", "6:"];
	for (const line of tagLines) assert recordsOn(both[1], line).join("\n") == recordsOn(both[0], line).join("\n"), recordsDiff(recordsOn(both[0], line), recordsOn(both[1], line));
}

test "a module pass that returns the module unchanged keeps every declaration, parameter and import record at its name" {
	const both = recordsWithoutAndWithPass();
	assert !both[0].some((r): boolean => r.startsWith("error")), both[0].join("\n");
	assert both[1].join("\n") == both[0].join("\n"), recordsDiff(both[0], both[1]);
}

const TEMPLATE_PASS = KEEP_PASS + `
export macro template(mod: Node): Node {
	let stmts: Node[] = [];
	for (const s of mod.programStmts) {
		if (s.kind != NodeKind.FunctionDecl || s.fnName != "App") {
			stmts.push(s);
			continue;
		}
		const L = s.line;
		const C = s.column;
		stmts.push({ kind: NodeKind.FunctionDecl, line: L, column: C, fnName: "appTemplate", params: ["env"], fnParamTypes: ["E"], fnBody: s.fnBody, fnFlags: "gen:E", fnReturnType: "number", fnDefaults: [], nativeName: "", nameLocation: s.nameLocation });
		const call: Node = { kind: NodeKind.CallExpr, line: L, column: C, callee: { kind: NodeKind.Identifier, line: L, column: C, name: "appTemplate" }, arguments: [{ kind: NodeKind.NumberLiteral, line: L, column: C, value: 1, isFloat: false, intVal: 1, outOfRangeText: "", isBitPattern: false }], isDirectCall: false, resolvedOverloadIdx: -1 };
		stmts.push({ kind: NodeKind.FunctionDecl, line: L, column: C, fnName: "App", params: [], fnParamTypes: [], fnBody: { kind: NodeKind.BlockStmt, line: L, column: C, statements: [{ kind: NodeKind.ReturnStmt, line: L, column: C, argument: call }] }, fnFlags: "", fnReturnType: "number", fnDefaults: [], nativeName: "", nameLocation: s.nameLocation });
	}
	return { kind: NodeKind.Program, line: mod.line, column: mod.column, programStmts: stmts };
}
`;

const TEMPLATED = `import { view } from "./pass";
function View(): number { return 0; }
function Card(props: { title: string }): number { return 1; }
function App(): number {
	const v: number = <View />;
	return <Card title="one" />;
}
`;

test "a module pass that moves a component's body into a generic function it builds keeps the tag and attribute records of that body" {
	const rows = mainRecords("template", TEMPLATE_PASS, TEMPLATED);
	for (const row of ["5:21-25 View", "6:10-14 Card", "6:15-20 title"]) assert rows.includes(row), rows.join("\n");
}

// The element macro answers a component tag with a generic call whose props hold an arrow, every node
// stamped at the element's `<` (as a UI element macro does); a child element nests one invocation deeper.
// The checker re-checks the arrow once the generic's props are inferred.
const STAMPED_PASS = `import { Node, NodeKind } from "std/meta";

export function stampedHelper(): number { return 1; }
export function mount<P>(props: P): number { return 1; }

export macro element(n: Node): Node {
	const L = n.line;
	const C = n.column;
	let body: Node = { kind: NodeKind.CallExpr, line: L, column: C, callee: { kind: NodeKind.Identifier, line: L, column: C, name: "stampedHelper" }, arguments: [], isDirectCall: false, resolvedOverloadIdx: -1 };
	for (const c of n.jsxChildren) {
		if (c.kind === NodeKind.JSXElement) body = { kind: NodeKind.MacroInvocation, line: c.line, column: c.column, macroName: "element", macroArgs: [c] };
	}
	const child: Node = { kind: NodeKind.ArrowFunction, line: L, column: C, arrowParams: [], arrowParamTypes: [], arrowFlags: "", arrowReturnType: "number", arrowBody: body };
	const props: Node = { kind: NodeKind.ObjectLiteral, line: L, column: C, properties: [child], keys: ["child"] };
	return { kind: NodeKind.CallExpr, line: L, column: C, callee: { kind: NodeKind.Identifier, line: L, column: C, name: "mount" }, arguments: [props], isDirectCall: false, resolvedOverloadIdx: -1 };
}

export converter frameNode(n: Node): number {
	return { kind: NodeKind.MacroInvocation, line: n.line, column: n.column, macroName: "element", macroArgs: [n] };
}
`;

const STAMPED = `import { frameNode } from "./pass";
function Frame(): number { return 0; }
const a: number = <Frame />;
const b: number = <Frame>
	<Frame />
</Frame>;
`;

const STAMPED_TEMPLATED = `import { frameNode } from "./pass";
function Frame(): number { return 0; }
function App(): number {
	const a: number = <Frame />;
	const b: number = <Frame>
		<Frame />
	</Frame>;
	return a + b;
}
`;

function answersAt(macro: string, passSource: string, mainSource: string, at: int32[][]): string[] {
	const session = createCheckSession(false);
	const graph = checkWithPass(passSource, macro, mainSource, session);
	const out: string[] = [];
	for (const mod of graph.modules) {
		for (const e of mod.errors) {
			if (e.severity == ErrorSeverity.Error) out.push(`error ${mod.path}: ${e.message}`);
		}
	}
	const ctx = session.checks.get("/mp/src/main.ms");
	if (ctx == null) return ["main.ms was not checked"];
	for (const p of at) {
		const found = sgQueryAtPosition(ctx, p[0], p[1]);
		out.push(`${p[0]}:${p[1]} ${found == null ? "nothing" : found.name}`);
	}
	return out;
}

test "a tag a macro answers with a generic call holding an arrow still answers a position query with the tag" {
	const got = answersAt("", STAMPED_PASS, STAMPED, [[3, 20], [4, 20], [5, 3]]);
	assert got.join("\n") == "3:20 Frame\n4:20 Frame\n5:3 Frame", got.join("\n");
}

test "a tag in a component body a module pass moves into a generic function still answers a position query with the tag" {
	const got = answersAt("template", STAMPED_PASS + TEMPLATE_PASS.slice(KEEP_PASS.length), STAMPED_TEMPLATED, [[4, 21], [5, 21], [6, 4]]);
	assert got.join("\n") == "4:21 Frame\n5:21 Frame\n6:4 Frame", got.join("\n");
}
