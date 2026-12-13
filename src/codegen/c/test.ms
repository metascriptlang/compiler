// C Codegen — Test Infrastructure
//
// Handles test-build-only emission:
//   - genTestDeclNode: TestDecl → static wrapper function + register entry
//   - emitTestHeader: #include "runtime/core/testRunner.h"
//   - emitTestTable: MsTestEntry[] (non-static, referenced by dispatcher)
//   - genTestDispatcher: replaces genProjectDispatcher for test builds
//
// Only active when isTestBuild=true. Production builds strip TestDecl entirely.
// Runner: std/test/runner.cms, loaded only into a test build; its C ABI is runtime/core/testRunner.h.

import { Node, NodeKind, TestDeclData, BlockStmtData } from "../../ast/node";
import {
	CGen, CSection, Builder,
	createProc, createBuilder, addLine, addNewline, sec, extract, emitProcBody,
} from "./context";
import { genStmt } from "./statements";
import { mangleModuleName, buildModuleNameRoots } from "./names";
import { escapeCString } from "./literals";
import { DynamicModulePlan } from "../../module/graph";

// ===== Test Declaration → Wrapper Function =====
// Emits: static void __ms_test_N(void) { body }
// Registers entry in g.testEntries for later table emission.

export function genTestDeclNode(g: CGen, node: Readonly<Node>): void {
	if (!g.isTestBuild) return;
	const d = node.data as TestDeclData;
	if (d.testBody == null) return;

	const funcName = `__ms_test_${g.nextTestId.toString()}`;
	g.nextTestId = g.nextTestId + 1;

	const procs = sec(g, CSection.Procs);
	addLine(procs, `static void ${funcName}(void) {`);

	if (d.testBody.kind == NodeKind.BlockStmt) {
		const bd = d.testBody.data as BlockStmtData;
		const p = createProc(funcName);
		g.currentProc = p;
		for (const stmt of bd.statements) {
			genStmt(g, p, stmt);
		}
		emitProcBody(p, procs);
		g.currentProc = null;
	}

	addLine(procs, "}");
	addNewline(procs);

	g.testEntries.push({ name: d.testName, funcName });
}

// ===== Test Header Emission =====

export function emitTestHeader(g: CGen): void {
	if (!g.isTestBuild) return;
	addLine(sec(g, CSection.Headers), "#include \"runtime/core/testRunner.h\"");
}

// ===== Test Table =====
// Every module in a test build emits:
//   MsTestEntry __ms_tests_<mod>[] = { ... {NULL,NULL,NULL} };
//
// Non-static so the dispatcher can reference it in the MsTestModule array.
// Modules with 0 tests emit an empty table (just the sentinel).

export function emitTestTable(g: CGen): void {
	if (!g.isTestBuild) return;

	const procs = sec(g, CSection.Procs);
	const modName = mangleModuleName(g.emissionFacts.moduleNameRoots!, g.modulePath);
	const tableName = `__ms_tests_${modName}`;

	// Test entry table (non-static, referenced by dispatcher)
	const hdrs = sec(g, CSection.ProcHeaders);
	addLine(hdrs, `MsTestEntry ${tableName}[];`);
	addLine(procs, `MsTestEntry ${tableName}[] = {`);
	for (const entry of g.testEntries) {
		const escaped = escapeCString(entry.name);
		addLine(procs, `  {"${escaped}", NULL, ${entry.funcName}},`);
	}
	addLine(procs, "  {NULL, NULL, NULL}");
	addLine(procs, "};");
	addNewline(procs);
}

// ===== Test Dispatcher =====
// Replaces genProjectDispatcher for test builds.
// Runs all module DatInit + Init, then calls each module's test runner.

export function genTestDispatcher(
	modulePaths: string[],
	testedPaths: string[],
	entryPath: string,
	timings: boolean = false,
	plan: DynamicModulePlan = new DynamicModulePlan(),
	evaluatedAlone: HashSet<string>[] = [],
): string {
	const b = createBuilder();

	addLine(b, "#define MS_TEST_BUILD 1");
	addLine(b, "#include \"runtime/core/system.h\"");
	addLine(b, "#include \"runtime/core/testRunner.h\"");
	addNewline(b);

	// Forward declarations: init functions + test entry tables
	for (const mp of modulePaths) {
		const modName = mangleModuleName(buildModuleNameRoots(), mp);
		addLine(b, `void ${modName}__DatInit000(void);`);
		addLine(b, `void ${modName}__Init000(void);`);
	}
	for (const mp of testedPaths) {
		addLine(b, `extern MsTestEntry __ms_tests_${mangleModuleName(buildModuleNameRoots(), mp)}[];`);
	}
	addNewline(b);

	// Globals needed by module init code
	addLine(b, "int cmdCount;");
	addLine(b, "char** cmdLine;");
	addLine(b, "char** gEnv;");
	addLine(b, "int msProgramResult;");
	addNewline(b);

	emitModuleRecords(b, plan, new HashSet<string>(), new HashSet<string>());

	const initPaths = modulePaths.filter((mp: string): boolean => !plan.lazy.has(mp));
	if (evaluatedAlone.length > 0) {
		addLine(b, "static void (*const __ms_inits[])(void) = {");
		for (const mp of initPaths) addLine(b, `  ${mangleModuleName(buildModuleNameRoots(), mp)}__Init000,`);
		addLine(b, "};");
		for (let t = 0; t < testedPaths.length; t++) {
			const evaluated: string[] = [];
			for (let i = 0; i < initPaths.length; i++) if (evaluatedAlone[t].has(initPaths[i])) evaluated.push(`${i}`);
			addLine(b, `static const int __ms_evaluated_${t}[] = {${evaluated.concat(["-1"]).join(", ")}};`);
		}
		addLine(b, "static const struct { const char* path; const int* inits; } __ms_alone[] = {");
		for (let t = 0; t < testedPaths.length; t++) addLine(b, `  {"${escapeCString(testedPaths[t])}", __ms_evaluated_${t}},`);
		addLine(b, "  {NULL, NULL}");
		addLine(b, "};");
		addNewline(b);
	}

	addLine(b, "int main(int argc, char** argv, char** env) {");
	addLine(b, "  cmdLine = argv;");
	addLine(b, "  cmdCount = argc;");
	addLine(b, "  gEnv = env;");
	addNewline(b);

	if (plan.records.length > 0) addLine(b, `  msModuleTableRegister(msModuleRecords, ${plan.records.length});`);
	for (const mp of modulePaths) {
		addLine(b, `  ${mangleModuleName(buildModuleNameRoots(), mp)}__DatInit000();`);
	}
	if (evaluatedAlone.length > 0) {
		addLine(b, "  const int* alone = NULL;");
		addLine(b, "  for (int a = 1; a < argc; a++) {");
		addLine(b, "    if (strncmp(argv[a], \"--module=\", 9) != 0) continue;");
		addLine(b, "    for (int m = 0; __ms_alone[m].path != NULL; m++) if (strcmp(argv[a] + 9, __ms_alone[m].path) == 0) alone = __ms_alone[m].inits;");
		addLine(b, "  }");
		addLine(b, "  if (alone != NULL) for (int i = 0; alone[i] >= 0; i++) __ms_inits[alone[i]]();");
		addLine(b, `  else for (int i = 0; i < ${initPaths.length}; i++) __ms_inits[i]();`);
	} else {
		for (const mp of initPaths) addLine(b, `  ${mangleModuleName(buildModuleNameRoots(), mp)}__Init000();`);
	}
	addNewline(b);

	// Build module descriptor table and call runtime
	addLine(b, "  MsTestModule __ms_modules[] = {");
	for (const mp of testedPaths) {
		const modName = mangleModuleName(buildModuleNameRoots(), mp);
		const escaped = escapeCString(mp);
		addLine(b, `    {"${escaped}", __ms_tests_${modName}},`);
	}
	addLine(b, "    {NULL, NULL}");
	addLine(b, "  };");
	const runner = timings ? "ms_test_main_timed" : "ms_test_main";
	addLine(b, `  return ${runner}(__ms_modules, argc, (const char**)argv);`);
	addLine(b, "}");

	return extract(b);
}

test "test dispatcher keeps the legacy runner by default" {
	const generated = genTestDispatcher([], [], "");
	assert generated == genTestDispatcher([], [], "", false);
	assert generated.includes("return ms_test_main(__ms_modules, argc, (const char**)argv);");
	assert !generated.includes("ms_test_main_timed");
}

test "test dispatcher registers module records and leaves a lazy module's body to import()" {
	const plan = new DynamicModulePlan();
	plan.records.push("/late.ms");
	plan.lazy.add("/late.ms");
	plan.requested.push([]);
	const generated = genTestDispatcher(["/late.ms", "/main.ms"], ["/main.ms"], "/main.ms", false, plan);
	assert generated.includes("msModuleTableRegister(msModuleRecords, 1);");
	assert generated.includes("__Init000, .deinit = NULL");
	assert generated.split("__Init000();").length == 2;
}

test "a test dispatcher given what each tested module evaluates alone runs only that for the module --module= names" {
	const whole = genTestDispatcher(["/shared.ms", "/a.ms", "/b.ms", "/main.ms"], ["/a.ms", "/b.ms"], "/main.ms");
	assert whole.split("__Init000();").length == 5 && !whole.includes("__ms_alone");
	const aAlone = new HashSet<string>();
	aAlone.add("/shared.ms");
	aAlone.add("/a.ms");
	const bAlone = new HashSet<string>();
	bAlone.add("/b.ms");
	const generated = genTestDispatcher(["/shared.ms", "/a.ms", "/b.ms", "/main.ms"], ["/a.ms", "/b.ms"], "/main.ms", false, new DynamicModulePlan(), [aAlone, bAlone]);
	assert generated.includes("static const int __ms_evaluated_0[] = {0, 1, -1};") && generated.includes("static const int __ms_evaluated_1[] = {2, -1};"), generated;
	assert generated.includes('{"/b.ms", __ms_evaluated_1},') && generated.includes("else for (int i = 0; i < 4; i++) __ms_inits[i]();"), generated;
	assert !generated.includes("__Init000();"), generated;
}

test "timed test dispatcher preserves the native argv" {
	const generated = genTestDispatcher([], [], "", true);
	assert generated.includes("return ms_test_main_timed(__ms_modules, argc, (const char**)argv);");
	assert generated.includes("cmdLine = argv;");
	assert generated.includes("cmdCount = argc;");
}

export function emitModuleRecords(b: Builder, plan: DynamicModulePlan, emptyInits: HashSet<string>, deinits: HashSet<string>): void {
	if (plan.records.length == 0) return;
	for (let i = 0; i < plan.records.length; i += 1) {
		if (plan.requested[i].length == 0) continue;
		let list = "";
		for (const at of plan.requested[i]) list = list == "" ? `${at}` : `${list}, ${at}`;
		addLine(b, `static const int32_t msModuleRequested${i}[] = { ${list} };`);
	}
	addLine(b, `static msModuleRecord msModuleRecords[${plan.records.length}] = {`);
	b.indent += 1;
	for (let i = 0; i < plan.records.length; i += 1) {
		const mp = plan.records[i];
		const modName = mangleModuleName(buildModuleNameRoots(), mp);
		if (!plan.lazy.has(mp)) {
			addLine(b, `{ .name = "${modName}", .status = MS_MODULE_EVALUATED },`);
			continue;
		}
		const init = emptyInits.has(mp) ? "NULL" : `${modName}__Init000`;
		const deinit = deinits.has(mp) ? `${modName}__Deinit000` : "NULL";
		const requested = plan.requested[i].length > 0 ? `msModuleRequested${i}` : "NULL";
		const tla = plan.topLevelAwait.has(mp) ? ", .hasTLA = true" : "";
		addLine(b, `{ .name = "${modName}", .init = ${init}, .deinit = ${deinit}, .requested = ${requested}, .requestedCount = ${plan.requested[i].length}, .status = MS_MODULE_PENDING${tla} },`);
	}
	b.indent -= 1;
	addLine(b, "};");
	addNewline(b);
}

// escapeCString imported from literals.ms
