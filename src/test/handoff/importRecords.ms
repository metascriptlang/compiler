// A std module's imports are read from its own import record when its source and the parse defines
// match one, so a warm load discovers the graph without lexing or parsing the module; any other
// source or define is a counted miss for that module alone, and the graph comes out as a cold load
// gives it.
import { writeFile, removeAll, ensureDir, exists, readDir } from "std/fs";
import { join, dirname } from "std/fs/path";
import { cwd, env } from "std/process";
import { localCacheDir } from "../../utils/cachePaths";
import { hashContent } from "../../utils/contentHash";
import { createFileSystemProvider, registerHeaderCache, loadModule, useImportRecords, importRecordReport } from "../../module/loader";
import { createModuleGraph, ModuleGraph, findModule } from "../../module/graph";
import { createDefaultConfig, Backend } from "../../module/resolver";
import { headerModuleKey, lookupHeaderModule, storeHeaderModule, toolchainStamp } from "../../compiler/cache";
import { BuildCacheState } from "../../compiler/options";
import { flowsEnable, timesRecorded } from "../../compiler/flows";
import { DefineTable, createDefineTable, initDefines, applyDefineSwitch } from "../../compiler/defines";

const RUN_TAG = hashContent(`${Date.now()}`).slice(0, 16);

function put(dir: string, rel: string, text: string): void {
	const path = join(dir, rel);
	ensureDir(dirname(path));
	if (!writeFile(path, text).ok) throw new Error(`cannot write ${path}`);
}

function chain(tag: string): string {
	const dir = join(cwd(), `out/test/importRecords${tag}`);
	removeAll(dir);
	for (let i = 0; i < 5; i += 1) {
		put(dir, `m${i}.ms`, `${i < 4 ? `import { v${i + 1} } from "./m${i + 1}";\n` : ""}export const v${i} = ${i}; // ${RUN_TAG}\n`);
	}
	return dir;
}

class Load {
	graph: ModuleGraph = createModuleGraph();
	hits: int32 = 0;
	misses: int32 = 0;
	parses: int32 = 0;
	report: string = "";
}

function load(dir: string, records: boolean, defines: DefineTable = createDefineTable()): Load {
	registerHeaderCache(headerModuleKey, lookupHeaderModule, storeHeaderModule);
	const config = createDefaultConfig(Backend.C, "");
	config.defines = defines;
	const out = new Load();
	const provider = createFileSystemProvider();
	provider.cacheDir = localCacheDir();
	provider.toolchainStamp = toolchainStamp(new BuildCacheState());
	useImportRecords(provider, records, config);
	flowsEnable(true);
	loadModule(out.graph, join(dir, "m0.ms"), provider, config, 1);
	out.parses = timesRecorded("load.parse") as int32;
	flowsEnable(false);
	out.report = importRecordReport(provider.importRecords);
	out.hits = provider.importRecords.hits;
	out.misses = provider.importRecords.misses;
	return out;
}

function shape(l: Load): string {
	let out = l.graph.loadOrder.join(",");
	for (const path of l.graph.loadOrder) out = `${out}|${findModule(l.graph, path)!.imports.map((e) => `${e.sourceSpecifier}=${e.sourcePath}:${e.names.join("+")}`).join(",")}`;
	return out;
}

function privateStore(tag: string): string {
	const root = join(cwd(), `out/test/importRecordsStore${tag}`);
	removeAll(root);
	env.set("MSC_GLOBAL_CACHE_DIR", root);
	return root;
}

test "a warm load discovers the graph from import records and parses no module" {
	const root = privateStore("Warm");
	const dir = chain("Warm");
	const cold = load(dir, true);
	assert cold.hits == 0 && cold.misses == 5 && cold.parses == 5;
	const warm = load(dir, true);
	assert warm.hits == 5 && warm.misses == 0 && warm.parses == 0;
	assert shape(warm) == shape(cold);
	assert shape(warm) == shape(load(dir, false));
	assert !exists(join(root, "prelude"));
}

test "an import edited in one module is a miss for that module only" {
	privateStore("Edit");
	const dir = chain("Edit");
	const cold = load(dir, true);
	put(dir, "m2.ms", `import { v3 } from "./m3";\nimport { v4 } from "./m4";\nexport const v2 = 2; // ${RUN_TAG}\n`);
	const edited = load(dir, true);
	assert edited.hits == 4 && edited.misses == 1 && edited.parses == 1;
	assert shape(edited) == shape(load(dir, false));
	assert shape(edited) != shape(cold);
}

test "an import added under a define is a miss when the define changes" {
	privateStore("Define");
	const dir = chain("Define");
	put(dir, "m1.ms", `import { v2 } from "./m2";\nwhen (probeFlag) {\n\timport { v4 } from "./m4";\n}\nexport const v1 = 1; // ${RUN_TAG}\n`);
	const flagged = createDefineTable();
	initDefines(flagged, "c", "linux", "amd64", "drc", 0);
	applyDefineSwitch(flagged, "-d:probeFlag");
	const plain = createDefineTable();
	initDefines(plain, "c", "linux", "amd64", "drc", 0);
	const first = load(dir, true, flagged);
	assert first.misses == 5 && first.hits == 0;
	const other = load(dir, true, plain);
	assert other.misses == 5 && other.hits == 0;
	assert shape(other) == shape(load(dir, false, plain));
	assert shape(other) != shape(first);
	const again = load(dir, true, flagged);
	assert again.hits == 5 && again.parses == 0;
	assert shape(again) == shape(first);
}

function spoil(dir: string): int32 {
	let n: int32 = 0;
	for (const entry of readDir(dir)) {
		if (entry.endsWith("/")) n += spoil(join(dir, entry.slice(0, entry.length - 1)));
		else if (entry.endsWith(".hi")) {
			writeFile(join(dir, entry), "MSHM1\n\n--\nnot a record");
			n += 1;
		}
	}
	return n;
}

test "a foreign record is a counted miss and the parse gives the graph" {
	const root = privateStore("Foreign");
	const dir = chain("Foreign");
	const cold = load(dir, true);
	assert spoil(join(root, "headers")) == 5;
	const after = load(dir, true);
	assert after.hits == 0 && after.misses == 5 && after.parses == 5;
	assert after.report.includes("corruptx5");
	assert shape(after) == shape(cold);
}
