import { platform } from "std/process";
import { Node } from "../../ast/node";
import { checkModuleGraph, createCheckSession, CheckSession } from "../../checker/orchestrator";
import { GcMode } from "../../checker/context";
import { hostTargetInfo } from "../../checker/types";
import { lookupModuleProgram } from "../../checker/instantiate";
import { dbParse } from "../../compiler/transam/index";
import { ModuleGraph, findModule } from "../../module/graph";
import { MapEntry, createMapProvider, loadModuleGraph } from "../../module/loader";
import { resetBuildState } from "../../compiler/buildSession";

const LIB = "export function twice(n: int32): int32 { return n * 2; }";
const MAIN = "import { twice } from \"./lib\";\nconst v: int32 = twice(3);\n";

function load(entries: MapEntry[]): ModuleGraph {
	return loadModuleGraph(entries[entries.length - 1].entryPath, createMapProvider(entries));
}

function checksLoaderTrees(entries: MapEntry[], session: CheckSession | null): string {
	const graph = load(entries);
	const trees: Node[] = [];
	for (const e of entries) trees.push(findModule(graph, e.entryPath).program!);
	checkModuleGraph(graph, "", ".cms", platform, hostTargetInfo(), GcMode.Drc, null, session);
	for (let i = 0; i < entries.length; i += 1) {
		const mod = findModule(graph, entries[i].entryPath);
		if (mod.errors.length > 0) return `${mod.path}: ${mod.errors[0].message}`;
		if (lookupModuleProgram(graph.dispatchRegistry.instantiation, mod.path) != trees[i]) return `${mod.path} was checked on a copy of its parse`;
	}
	return "";
}

test "a build checks each module on the tree the loader parsed" {
	resetBuildState();
	const imported = checksLoaderTrees([{ entryPath: "/src/lib.ms", entrySource: LIB }, { entryPath: "/src/main.ms", entrySource: MAIN }], null);
	assert imported == "", imported;
	resetBuildState();
	const cycle = checksLoaderTrees([
		{ entryPath: "/cyc/b.ms", entrySource: "import { a } from \"./a\";\nexport function b(n: int32): int32 { return n > 0 ? a(n - 1) : 0; }" },
		{ entryPath: "/cyc/a.ms", entrySource: "import { b } from \"./b\";\nexport function a(n: int32): int32 { return b(n); }\nconst r: int32 = a(2);\n" },
	], null);
	assert cycle == "", cycle;
}

test "a session rechecks the importer of a changed interface on the tree its next load parsed" {
	resetBuildState();
	const session = createCheckSession(true);
	const first = checksLoaderTrees([{ entryPath: "/s/lib.ms", entrySource: LIB }, { entryPath: "/s/main.ms", entrySource: MAIN }], session);
	assert first == "", first;
	const edited = "export function twice(n: int32): int32 { return n + n; }\nexport function thrice(n: int32): int32 { return n * 3; }";
	const second = checksLoaderTrees([{ entryPath: "/s/lib.ms", entrySource: edited }, { entryPath: "/s/main.ms", entrySource: MAIN }], session);
	assert second == "", second;
	assert session.rechecked.has("/s/main.ms");
}

test "reading a parse the check took fails loud" {
	resetBuildState();
	const session = createCheckSession(true);
	const checked = checksLoaderTrees([{ entryPath: "/r/lib.ms", entrySource: LIB }, { entryPath: "/r/main.ms", entrySource: MAIN }], session);
	assert checked == "", checked;
	let refused = "";
	try {
		dbParse(session.db!, "/r/main.ms");
	} catch (e) {
		refused = e.message;
	}
	assert refused.indexOf("internal: dbParse") == 0, refused;
}

const TIDY = "export function tidy(n: int32): int32 { return n + 1; }\n";
const HOOKED = "import { tidy } from \"./lib\";\nexport class Res { n: int32 = 0; }\nfunction onDestroy(this r: Res): void { tidy(r.n); }\nexport function release(): int32 { return 1; }\n";
const OUTER = "import { release } from \"./mid\";\nexport class Holder { k: int32 = 0; }\nfunction onDestroy(this h: Holder): void { release(); }\nconst h = new Holder();\n";

function rechecksAfterBodyEdits(session: CheckSession, edits: string[]): string {
	const out: string[] = [];
	for (const lib of edits) {
		const graph = load([{ entryPath: "/h/lib.ms", entrySource: lib }, { entryPath: "/h/mid.ms", entrySource: HOOKED }, { entryPath: "/h/main.ms", entrySource: OUTER }]);
		checkModuleGraph(graph, "", ".cms", platform, hostTargetInfo(), GcMode.Drc, null, session);
		for (const path of graph.loadOrder) if (findModule(graph, path).errors.length > 0) return `${path}: ${findModule(graph, path).errors[0].message}`;
		const names: string[] = [];
		for (const path of session.rechecked) names.push(path.slice(3));
		names.sort();
		out.push(names.join(","));
	}
	return out.join(" | ");
}

test "a module checked again for a body it reads keeps the implementation its readers read, its text unchanged" {
	resetBuildState();
	const session = createCheckSession(true);
	const steps = rechecksAfterBodyEdits(session, [TIDY, TIDY.replace("n + 1", "n + 2"), TIDY.replace("n + 1", "n + 3"), TIDY.replace("n + 1", "n + 4")]);
	assert steps.slice(steps.indexOf(" | ") + 3) == "lib.ms,mid.ms | lib.ms,mid.ms | lib.ms,mid.ms", steps;
}
