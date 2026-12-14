import { availableParallelism } from "std/os";
import { configure, configureCached, nodeById, BuildGraph, GraphNode, ConfigureProblem } from "./configure";
import { newExecution, executeNode, planRunsStep, Execution } from "./execute";
import { printSummary } from "./summary";
import { newInputWatch, setInputs, awaitChange, settle } from "./watch";
import { writeStdout } from "std/io";
import { CliOptions, SummaryMode } from "../options";
import { error, bold, dim, success } from "../../utils/color";
import { execFile } from "std/process";
import { msModuleExtensions } from "../../module/resolver";

export function namesGraphNode(arg: string): boolean {
	return !arg.includes("/") && !arg.includes("\\") && !msModuleExtensions.some((ext: string): boolean => arg.endsWith(ext));
}

function programArgs(extra: string[]): string[] {
	return extra.length > 0 && extra[0] == "--" ? extra.slice(1, extra.length) : extra;
}

function exportList(g: BuildGraph): string {
	return g.exportNames.length == 0 ? "no node" : g.exportNames.join(", ");
}

function describeNode(n: GraphNode): string {
	return n.description != "" ? n.description : n.kind;
}

function listNodes(g: BuildGraph): void {
	for (let i = 0; i < g.exportNames.length; i += 1) {
		const n = nodeById(g, g.exportIds[i]);
		const mark = g.exportIds[i] == g.defaultId ? " (default)" : "";
		console.log(`${bold(g.exportNames[i])}${mark}  ${dim(describeNode(n))}`);
	}
	if (g.defaultId >= 0 && !g.exportIds.includes(g.defaultId)) console.log(`${bold("default")}  ${dim(describeNode(nodeById(g, g.defaultId)))}`);
	for (const o of g.options) console.log(`-D${bold(o.name)}=…  ${dim(o.description)}`);
	for (const l of g.systemLibraries) console.log(`-f${l.enabled ? "no-" : ""}sys=${bold(l.name)}  ${dim(`system integration, ${l.enabled ? "enabled (-fno-sys disables)" : "disabled (-fsys enables)"}`)}`);
}

function selectNode(g: BuildGraph, name: string): int32 {
	if (name == "") {
		if (g.defaultId < 0) throw new Error(`build.ms has no default node; name one (msc build <node>) or add \`export default <node>\`; it exports ${exportList(g)}`);
		return g.defaultId;
	}
	const at = g.exportNames.indexOf(name);
	if (at < 0) throw new Error(`build.ms exports no node '${name}'; it exports ${exportList(g)}`);
	return g.exportIds[at];
}

function reportProblems(problems: ConfigureProblem[]): int32 {
	for (const p of problems) console.log(`${error("error")}: ${p.file}${p.line > 0 ? `:${p.line}` : ""}: ${p.message}`);
	return 1;
}

function buildRound(g: BuildGraph, opts: CliOptions, projectRoot: string, id: int32, passArgs: string[], run: boolean, read: string[], readDirs: string[]): int32 {
	const target = nodeById(g, id);
	const x = newExecution(g, opts, projectRoot, opts.dryRun, passArgs, id, opts.graphJobs > 0 ? opts.graphJobs : Math.max(1, availableParallelism()));
	let code = 1;
	try {
		code = reportRound(x, opts, id, target, passArgs, run);
	} catch (e) {
		console.log(`${error("error")}: ${e.message}`);
	}
	for (const path of x.hashed) read.push(path);
	for (const path of x.hashedDirs) readDirs.push(path);
	return code;
}

function reportRound(x: Execution, opts: CliOptions, id: int32, target: GraphNode, passArgs: string[], run: boolean): int32 {
	const out = executeNode(x, id);
	if (x.reused.length > 0) console.log(dim(`reused: ${x.reused.join(", ")}`));
	if (x.dryRun) return 0;
	printSummary(x, id, opts.graphSummary);
	if (x.failures > 0) return 1;
	if (run && (target.kind == "executable" || target.kind == "test")) return execFile(out, passArgs) as int32;
	if (out != "" && target.kind != "step") console.log(success(`Built ${bold(target.name != "" ? target.name : "default")} → ${out}`));
	return 0;
}

function watchGraph(g: BuildGraph, opts: CliOptions, projectRoot: string, id: int32, passArgs: string[]): int32 {
	if (!opts.graphSummaryGiven) opts.graphSummary = SummaryMode.Line;
	const w = newInputWatch();
	while (true) {
		const read: string[] = [];
		const readDirs: string[] = [];
		buildRound(g, opts, projectRoot, id, passArgs, false, read, readDirs);
		const dirs = setInputs(w, read, readDirs);
		if (dirs == 0) throw new Error("--watch found no input file to watch: no node of this build reads a file");
		settle(w);
		writeStdout(`watching ${dirs} ${dirs == 1 ? "directory" : "directories"}\n`);
		awaitChange(w, opts.debounceMs);
	}
}

export function cmdBuildGraph(buildFile: string, projectRoot: string, opts: CliOptions, name: string, run: boolean): int32 {
	const configured = configureCached(buildFile, opts);
	if (!configured.ok) return reportProblems(configured.error);
	let g = configured.value;
	if (opts.listNodes) {
		listNodes(g);
		return 0;
	}
	try {
		if (g.run == null && planRunsStep(g, selectNode(g, name))) {
			const fresh = configure(buildFile, opts);
			if (!fresh.ok) return reportProblems(fresh.error);
			g = fresh.value;
		}
		const id = selectNode(g, name);
		const target = nodeById(g, id);
		if (run && target.kind != "executable" && target.kind != "test" && target.kind != "command") throw new Error(`msc run takes an executable, test or command node; '${name}' is a ${target.kind}`);
		if (opts.watch && run) throw new Error("--watch belongs to msc build; msc run starts the program once");
		if (opts.watch && opts.dryRun) throw new Error("--watch rebuilds, and --dry-run builds nothing, so there is nothing to watch");
		const passArgs = programArgs(opts.extraArgs);
		if (opts.watch) return watchGraph(g, opts, projectRoot, id, passArgs);
		return buildRound(g, opts, projectRoot, id, passArgs, run, [], []);
	} catch (e) {
		console.log(`${error("error")}: ${e.message}`);
		return 1;
	}
}
