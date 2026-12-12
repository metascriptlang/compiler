import { checkModuleGraph, loadStdGlobalImportModules } from "../../checker/orchestrator";
import { MapEntry, createMapProvider, loadModule, loadModuleGraph, moduleIdentity } from "../../module/loader";
import { ModuleGraph, createModuleGraph, findModule, ErrorSeverity } from "../../module/graph";
import { backendOfExtension, createDefaultConfig } from "../../module/resolver";
import { resolveRuntimeDir } from "../../utils/path";
import { join } from "std/fs/path";

function errorsOf(graph: ModuleGraph, path: string): string {
	const mod = findModule(graph, path);
	if (mod == null) return `no module ${path}`;
	return mod.errors.filter((e) => e.severity == ErrorSeverity.Error).map((e) => `${e.line}: ${e.message}`).join("\n");
}

const viewsModule = `export const tag = 1;
extern struct Failure from "msErr" { message: string; name: string; cause: Ptr<Failure> | null; }
extern struct Plain from "msPlain" { a: int32; next: Ptr<Plain> | null; drop: CFunction<(p: Ptr<void>) => void> | null; }`;

function errorsBeside(mainSource: string): string {
	const entries: MapEntry[] = [];
	entries.push({ entryPath: "/src/a.ms", entrySource: viewsModule });
	entries.push({ entryPath: "/src/main.ms", entrySource: "import { tag } from \"./a\";\n" + mainSource });
	const graph = loadModuleGraph("/src/main.ms", createMapProvider(entries));
	checkModuleGraph(graph, "");
	return errorsOf(graph, "/src/main.ms");
}

function errorsBesideStd(source: string): string {
	const stdPath = join(resolveRuntimeDir(), "std");
	const path = "/src/main.ms";
	const config = createDefaultConfig(backendOfExtension(".cms"), stdPath);
	const provider = createMapProvider([{ entryPath: path, entrySource: source }]);
	provider.useFileSystem = true;
	const graph = createModuleGraph();
	loadStdGlobalImportModules(graph, provider, config);
	loadModule(graph, path, provider, config, 1);
	checkModuleGraph(graph, stdPath, ".cms");
	return errorsOf(graph, moduleIdentity(path, config, provider));
}

test "externStructViews: a second extern struct of a C struct holding counted memory is refused when it declares other fields" {
	const fewer = errorsBeside("extern struct msErr { message: string; }");
	assert fewer.startsWith("2: extern struct 'msErr' declares the C struct 'msErr' as { message: string }, but extern struct 'Failure' at /src/a.ms:2 declares it as { message: string; name: string; cause: Ptr<Failure> | null }"), fewer;
	const reordered = errorsBeside("extern struct msErr { name: string; message: string; cause: Ptr<msErr> | null; }");
	assert reordered.contains("but extern struct 'Failure' at /src/a.ms:2"), reordered;
	const retyped = errorsBeside("extern struct Err from \"msErr\" { message: string; name: cstring; cause: Ptr<Err> | null; }");
	assert retyped.contains("as { message: string; name: cstring; cause: Ptr<Err> | null }"), retyped;
	const counted = errorsBeside("extern struct msPlain { a: int32; label: string; }");
	assert counted.contains("but extern struct 'Plain' at /src/a.ms:3"), counted;
}

test "externStructViews: extern structs of one C struct are accepted when they declare the same fields or hold no counted memory" {
	const same = errorsBeside("extern struct Err from \"msErr\" { message: string; name: string; cause: Ptr<Err> | null; }");
	assert same == "", same;
	const partial = errorsBeside("extern struct msPlain { a: int32; }\nextern struct Other from \"msPlain\" { drop: CFunction<(p: Ptr<void>) => void> | null; }");
	assert partial == "", partial;
}

test "externStructViews: a program's view of a std C struct that drops a counted field is refused, naming std's view" {
	const fewer = errorsBesideStd("extern struct msError { message: string; }\nconsole.log(new Error(\"boom\").message);");
	assert fewer.contains("1: extern struct 'msError' declares the C struct 'msError' as { message: string }, but extern struct ") && fewer.contains(" declares it as { message: string; name: string }"), fewer;
}
