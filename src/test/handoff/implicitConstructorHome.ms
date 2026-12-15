import { Symbol } from "../../ast/node";
import { CheckerContext } from "../../checker/context";
import { MapEntry, createMapProvider, loadModuleGraph } from "../../module/loader";
import { checkModuleGraph } from "../../checker/orchestrator";
import { lookupModuleCtx } from "../../checker/instantiate";
import { lookupLocal, symbolKey } from "../../checker/symbol";
import { ctorRoutineOf } from "../../checker/ctorRoutine";
import { resetBuildState } from "../../compiler/buildSession";

function ownerCheckedWith(user: string): CheckerContext | null {
	resetBuildState();
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/implicitCtorHome/b.ms", entrySource: "export function g<T>(x: T): T { return x; }\nexport class P { v: number = 1; }\nexport class Cell<T> { v: number = 1; }\nexport class Q extends P { w: number = 2; }" });
	entries.push({ entryPath: "/implicitCtorHome/a.ms", entrySource: user });
	const graph = loadModuleGraph(user == "" ? "/implicitCtorHome/b.ms" : "/implicitCtorHome/a.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	return lookupModuleCtx(graph.dispatchRegistry.instantiation, "/implicitCtorHome/b.ms");
}

function ctorKeyOf(user: string, className: string): string {
	const owner = ownerCheckedWith(user);
	if (owner == null) return "b unchecked";
	const cls: Symbol | null = lookupLocal(owner.table, className);
	const routine = ctorRoutineOf(cls);
	if (routine == null) return "no routine";
	const routines: string[] = [];
	for (const name of owner.disambTable.keys()) routines.push(name);
	routines.sort();
	return `${symbolKey(routine)} ${routine.itemModule == owner.itemModule ? "owner" : "importer"} ${routines.join(",")}`;
}

function usersOf(name: string): string {
	return `import { ${name} } from "./b";\nexport const x = new ${name}${name == "Cell" ? "<int32>" : ""}().v;`;
}

test "a class without a written constructor owns its routine after its own check" {
	assert ctorKeyOf("", "P").startsWith("P_init.0./implicitCtorHome/b.ms owner "), ctorKeyOf("", "P");
}

test "a user's new reaches the routine its class's own check minted" {
	assert ctorKeyOf(usersOf("P"), "P") == ctorKeyOf("", "P"), `${ctorKeyOf(usersOf("P"), "P")} vs ${ctorKeyOf("", "P")}`;
}

test "a generic class and a subclass of a class without a constructor do the same" {
	for (const name of ["Cell", "Q"]) {
		assert ctorKeyOf("", name).startsWith(`${name}_init.0./implicitCtorHome/b.ms owner `), ctorKeyOf("", name);
		assert ctorKeyOf(usersOf(name), name) == ctorKeyOf("", name), `${name}: ${ctorKeyOf(usersOf(name), name)} vs ${ctorKeyOf("", name)}`;
	}
}

function idSpaceAfter(user: string): string {
	const owner = ownerCheckedWith(user)!;
	const names: string[] = [];
	for (const name of owner.disambTable.keys()) names.push(`${name}=${owner.disambTable.get(name)}`);
	names.sort();
	return `${owner.nextItem} ${names.join(",")}`;
}

test "what a module's importers instantiate leaves the module's item ids and disambiguators alone" {
	const alone = idSpaceAfter("");
	const cell = "import { Cell } from \"./b\";\nexport const x = new Cell<int32>().v;";
	const fn = "import { g } from \"./b\";\nexport const x = g<string>(\"s\");";
	assert idSpaceAfter(cell) == alone, `class: ${idSpaceAfter(cell)} vs ${alone}`;
	assert idSpaceAfter(fn) == alone, `function: ${idSpaceAfter(fn)} vs ${alone}`;
}
