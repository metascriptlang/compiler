import { checkModuleGraph } from "../../checker/orchestrator";
import { findModule, ErrorSeverity } from "../../module/graph";
import { MapEntry, createMapProvider, loadModuleGraph } from "../../module/loader";
import { resetBuildState } from "../../compiler/buildSession";
import { hostTargetInfo } from "../../checker/types";
import { GcMode } from "../../checker/context";

function errorsOf(entries: MapEntry[], path: string): string[] {
	resetBuildState();
	const graph = loadModuleGraph("/src/main.ms", createMapProvider(entries));
	checkModuleGraph(graph, "", ".cms", "macos", hostTargetInfo(), GcMode.Drc, null, null, false, "console");
	const mod = findModule(graph, path);
	const out: string[] = [];
	if (mod == null) return ["no module"];
	for (const e of mod.errors) if (e.severity == ErrorSeverity.Error) out.push(e.message);
	return out;
}

const main: MapEntry = { entryPath: "/src/main.ms", entrySource: "import { f } from \"./m3\";\nconsole.log(f(2));" };

test "a name a cycle member imports from its peer without an export is refused naming module and name" {
	const errors = errorsOf([
		main,
		{ entryPath: "/src/m1.ms", entrySource: "import { nope } from \"./m3\";\nexport function g(): number { return 1; }" },
		{ entryPath: "/src/m3.ms", entrySource: "import { g } from \"./m1\";\nexport function f(n: number): number { return n + g(); }" },
	], "/src/m1.ms");
	assert errors.length == 1, errors.join(" | ");
	assert errors[0].indexOf("Module './m3' has no export 'nope'") >= 0, errors[0];
}

test "the refusal holds when the cycle is one module longer" {
	const errors = errorsOf([
		main,
		{ entryPath: "/src/m1.ms", entrySource: "import { nope } from \"./m3\";\nexport function g(): number { return 1; }" },
		{ entryPath: "/src/m2.ms", entrySource: "import { g } from \"./m1\";\nexport function h(): number { return g(); }" },
		{ entryPath: "/src/m3.ms", entrySource: "import { h } from \"./m2\";\nexport function f(n: number): number { return n + h(); }" },
	], "/src/m1.ms");
	assert errors.length == 1, errors.join(" | ");
	assert errors[0].indexOf("Module './m3' has no export 'nope'") >= 0, errors[0];
}
