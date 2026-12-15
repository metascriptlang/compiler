// Incremental-compilation oracle: msc run --target=raiser src/test/ic/run.ms, from the recompiler root.
// Each case in cases/ is a sequence of edits; every step's warm build must emit the same C as a cold build
// of the same sources, and its counts must match what the step declares. Format: cases/README.md.
// Env: MSC=<path to msc> (default ./msc, else installed msc), IC_ONLY=<case,names> (stdUnit names the std unit check,
// segments the replay with a new process per step under MSC_SEGMENTS=1: of the cases IC_ONLY names beside it, else of every case;
// lowered the same replay with a lowered-unit directory kept across the steps),
// IC_SLICE=<index>/<count> (instead of IC_ONLY: the checks whose position in the sorted cases, then the other checks,
// is index modulo count; segments and lowered replay only the slice's cases).
// IC_TIMES=<file> appends one row per msc process (cases/README.md).
import { execFileResult, ExecFileResult, exit, env, cwd } from "std/process";
import { spawn as spawnChild, ChildProcess, ChildStream } from "std/process/child";
import { ProcessErrorKind } from "std/process/errors";
import { readFile, writeFile, readDir, exists, ensureDir, remove, removeAll, copyFile, chmod } from "std/fs";
import { parseJson } from "std/serialize/json/parser";
import { at, length, getDynamicField } from "std/serialize/json/accessors";
import { asString, asInt32 } from "std/serialize/json/types";
import { checkedRowPayload, publishRows } from "../../utils/stampDirs";

function slashes(p: string): string {
	return p.replaceAll("\\", "/");
}

const ROOT = slashes(cwd());

function resolveMsc(): string {
	const explicit = slashes(env.get("MSC"));
	if (explicit != "") {
		if (explicit.indexOf("/") < 0) return explicit;
		return explicit.startsWith("/") || explicit.indexOf(":") >= 0 ? explicit : `${ROOT}/${explicit}`;
	}
	if (exists("./msc") || exists("./msc.exe")) return `${ROOT}/msc`;
	return "msc";
}

const MSC = resolveMsc();
env.set("NO_COLOR", "1");
env.set("MSC_NO_GLOBAL_CACHE", "1");
const CASES = `${ROOT}/src/test/ic/cases`;
const TMP = `${ROOT}/out/ic`;
// One store for the std unit and the std objects, private to this run: a build that starts from nothing of the case under test still starts from std checked once.
const SHARED_STORE = env.get("IC_SLICE") == "" ? `${TMP}/sharedStore` : `${TMP}/sharedStore-${env.get("IC_SLICE").replace("/", "of")}`;

function sharedStoreOn(): void {
	env.delete("MSC_NO_GLOBAL_CACHE");
	env.set("MSC_GLOBAL_CACHE_DIR", SHARED_STORE);
}

function sharedStoreOff(): void {
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	env.delete("MSC_GLOBAL_CACHE_DIR");
}

function onStore(cache: string, label: string, args: string[], cwd: string): ExecFileResult {
	env.set("MSC_CACHE_DIR", cache);
	sharedStoreOn();
	const r = timed(label, args, cwd);
	sharedStoreOff();
	return r;
}

// A cold hcr build of the watch replay, kept for the segments replay of the same step: the same command on the same sources.
const keptColds = new HashSet<string>();

interface IcStep {
	writes: HashMap<string, string>;
	attrs: HashMap<string, string>;
	line: int32;
}

class CaseFailure {
	reasons: string[] = [];
	verifyReasons: string[] = [];
}

function both(r: ExecFileResult): string {
	return r.output + r.errorOutput;
}

const TIMES = env.get("IC_TIMES");

function afterMarker(text: string, marker: string, stop: string): string {
	const at = text.indexOf(marker);
	if (at < 0) return "";
	const from = at + marker.length;
	const end = text.indexOf(stop, from);
	return text.slice(from, end < 0 ? text.length : end);
}

// IC_TIMES=<file> appends one row per msc process: label, wall ms, graph ms, std unit state, units loaded and transformed.
function timed(label: string, args: string[], cwd: string): ExecFileResult {
	if (TIMES == "") return execFileResult(MSC, args, cwd);
	const watching = args.some((a: string): boolean => a.startsWith("--watch"));
	const timeArgs = args.includes("--time") || args[0] != "build" || watching ? args : [...args, "--time"];
	const t0 = performance.now();
	const r = execFileResult(MSC, timeArgs, cwd);
	const wall = performance.now() - t0;
	const text = both(r);
	const row = [label, `${Math.round(wall)}`, afterMarker(text, "graph load+check in ", "ms"), afterMarker(text, "stdUnit: state=", " "), afterMarker(text, "lowered: loaded=", " "), afterMarker(text, " transformed=", " ")].join("\t") + "\n";
	const old = readFile(TIMES);
	writeFile(TIMES, (old.ok ? old.value : "") + row);
	return r;
}

function succeeded(r: ExecFileResult): boolean {
	return r.started && r.pipeOk && r.exitCode == 0 && r.signal == 0;
}

function read(path: string): string {
	const r = readFile(path);
	return r.ok ? r.value : "";
}

function put(path: string, content: string): void {
	const slash = path.lastIndexOf("/");
	if (slash > 0) ensureDir(path.slice(0, slash));
	if (!writeFile(path, content).ok) {
		console.log(`FAIL icRunner: cannot write ${path}`);
		exit(1);
	}
}

function flippedBooleanRows(text: string): string {
	const lines = text.split("\n");
	for (let i = 0; i < lines.length; i += 1) {
		const fields = lines[i].split("\t");
		if (fields.length <= 3 || fields[0] != "N" || fields[2] != "2" || fields[fields.length - 1] != "1") continue;
		fields[fields.length - 1] = "0";
		lines[i] = fields.join("\t");
		const changed = lines.join("\n");
		return changed.byteLength == text.byteLength ? changed : "";
	}
	return "";
}

function parseAttrs(text: string): HashMap<string, string> {
	const attrs = new HashMap<string, string>();
	for (const raw of text.split(";")) {
		const item = raw.trim();
		if (item == "") continue;
		const colon = item.indexOf(":");
		if (colon < 0) attrs.set(item, "");
		else attrs.set(item.slice(0, colon).trim(), item.slice(colon + 1, item.length).trim());
	}
	return attrs;
}

const KNOWN_ATTRS = ["expect", "noop", "body-edit", "iface-edit", "modules", "rechecked", "lowered", "rebuilt", "fails", "segments-restored", "segments-evict", "segments-flip-bool", "lowered-loaded", "env", "define", "lowered-mode", "lowered-missed", "analysed-green", "analysed-reused", "analysed-red", "analysed-restart", "analysed-unverified", "break-read", "emitted-reused", "analysed-settled", "alive-from-rows", "emitted-objects", "emitted-tree-free", "analysed-decoded", "elision-walked", "parsed", "vmonly-walked", "core-emitted", "raises-walked", "analysed-raises-stood"];

interface IcCase {
	steps: IcStep[];
	xfail: string;
	verify: boolean;
}

function parseCase(path: string): IcCase {
	const steps: IcStep[] = [];
	let xfail = "";
	let verify = false;
	let writes = new HashMap<string, string>();
	let file = "";
	let body: string[] = [];
	let lineNo = 0;
	const flush = (): void => {
		if (file != "") writes.set(file, body.join("\n") + "\n");
		file = "";
		body = [];
	};
	for (const raw of read(path).split("\n")) {
		lineNo += 1;
		const line = raw.endsWith("\r") ? raw.slice(0, raw.length - 1) : raw;
		if (line.startsWith("#!FILE ")) {
			flush();
			file = line.slice(7, line.length).trim();
		} else if (line.startsWith("#!STEP")) {
			flush();
			const attrs = parseAttrs(line.slice(6, line.length));
			for (const key of attrs.keys()) {
				if (!KNOWN_ATTRS.includes(key)) {
					console.log(`FAIL icRunner: ${path}:${lineNo}: unknown step attribute '${key}'`);
					exit(1);
				}
			}
			steps.push({ writes, attrs, line: lineNo });
			writes = new HashMap<string, string>();
		} else if (line == "#!VERIFY") {
			verify = true;
		} else if (line.startsWith("#!XFAIL ")) {
			xfail = line.slice(8, line.length).trim();
		} else if (line.startsWith("#!")) {
			console.log(`FAIL icRunner: ${path}:${lineNo}: unknown directive '${line}'`);
			exit(1);
		} else if (file != "") {
			body.push(line);
		}
	}
	if (file != "" || writes.size > 0) {
		console.log(`FAIL icRunner: ${path}: files after the last #!STEP belong to no step`);
		exit(1);
	}
	if (steps.length == 0 || !steps[0].writes.has("main.ms")) {
		console.log(`FAIL icRunner: ${path}: the first step must write main.ms, the build root`);
		exit(1);
	}
	return { steps, xfail, verify };
}

// `env: NAME=VALUE` sets a variable for this step's builds and the steps after it; the kept watch session sets it from its replay file.
// Rewrites the value of the first read the stored analysed unit of a module holds and seals the file again, so that only the read is wrong; "" when done, else why not.
function breakStoredRead(units: string, name: string): string {
	for (const f of readDir(units)) {
		if (!f.endsWith(".a")) continue;
		const sealed = read(`${units}/${f}`);
		const text = checkedRowPayload(sealed);
		if (text == null) continue;
		const lines = text.split("\n");
		if (lines.length < 3 || !lines[1].startsWith("K\t") || !lines[1].endsWith(`/${name}`)) continue;
		for (let i = 0; i < lines.length; i += 1) {
			if (!lines[i].startsWith("R\t")) continue;
			lines[i] = `${lines[i]}~`;
			return publishRows(`${units}/${f}`, lines.join("\n")) ? "" : `cannot write ${units}/${f}`;
		}
		return `the unit of ${name} stores no read`;
	}
	return `no analysed unit of ${name}`;
}

function applyStepEnv(step: IcStep): void {
	const text = step.attrs.get("env");
	if (text == null) return;
	const at = text.indexOf("=");
	if (at <= 0) {
		console.log(`FAIL icRunner: step at line ${step.line}: env wants NAME=VALUE, got '${text}'`);
		exit(1);
	}
	env.set(text.slice(0, at), text.slice(at + 1, text.length));
}

function clearStepEnv(steps: IcStep[]): void {
	for (const step of steps) {
		const text = step.attrs.get("env");
		if (text != null) env.delete(text.slice(0, text.indexOf("=")));
	}
}

// `define: NAME=VALUE` defines a name for this step's builds and the steps after it, as `--define` does.
function defineArgs(steps: IcStep[], upTo: int32): string[] {
	const args: string[] = [];
	for (let k = 0; k <= upTo; k += 1) if (steps[k].attrs.has("define")) args.push(`--define=${steps[k].attrs.get("define")!}`);
	return args;
}

function sourceStateKey(state: HashMap<string, string>, steps: IcStep[], upTo: int32): string {
	const parts: string[] = [];
	for (const [f, text] of state) parts.push(`${f.length}:${f}${text.length}:${text}`);
	parts.sort();
	for (let k = 0; k <= upTo; k += 1) if (steps[k].attrs.has("env")) parts.push(`env ${steps[k].attrs.get("env")!}`);
	for (const d of defineArgs(steps, upTo)) parts.push(d);
	return parts.join("\n");
}

function stepStateKeys(steps: IcStep[]): string[] {
	const state = new HashMap<string, string>();
	const keys: string[] = [];
	for (let k = 0; k < steps.length; k += 1) {
		for (const [f, text] of steps[k].writes) state.set(f, text);
		keys.push(sourceStateKey(state, steps, k));
	}
	return keys;
}

function cFilesIn(dir: string): string[] {
	const names: string[] = [];
	if (!exists(dir)) return names;
	for (const e of readDir(dir)) {
		if (e.endsWith(".c")) names.push(e);
	}
	names.sort();
	return names;
}

// "watch: build <n> <label> in <ms> ms (checked a/b, lowered c)"
interface WarmStatus {
	label: string;
	checked: int64;
	lowered: int64;
	text: string;
}

function parseStatus(line: string): WarmStatus {
	const words = line.split(" ");
	const at = line.indexOf("(checked ");
	const slash = line.indexOf("/", at);
	const lowAt = line.indexOf("lowered ", at);
	const close = line.indexOf(")", lowAt);
	return {
		label: words.length > 3 ? words[3] : "",
		checked: at < 0 ? -1 : parseInt(line.slice(at + 9, slash)),
		lowered: lowAt < 0 ? -1 : parseInt(line.slice(lowAt + 8, close)),
		text: line,
	};
}

// The project modules each successful build rechecked, in build order, read from its build.done events.
function recheckedPerBuild(eventsPath: string, work: string): string[][] {
	const builds: string[][] = [];
	for (const line of read(eventsPath).split("\n")) {
		if (!line.contains("\"event\":\"build.done\"")) continue;
		const at = line.indexOf("\"rechecked\":[");
		const names: string[] = [];
		if (at >= 0) {
			const list = line.slice(at + 13, line.indexOf("]", at));
			for (const item of list.split(",")) {
				const path = item.replaceAll("\"", "");
				if (path.startsWith(`${work}/`)) names.push(path.slice(work.length + 1, path.length));
			}
		}
		builds.push(names);
	}
	return builds;
}

function firstLine(s: string): string {
	const at = s.indexOf("\n");
	return at < 0 ? s : s.slice(0, at);
}

function isDigits(s: string): boolean {
	if (s == "") return false;
	for (let i: int32 = 0; i < s.byteLength; i += 1) {
		if (s.byteAt(i) < "0".code || s.byteAt(i) > "9".code) return false;
	}
	return true;
}

function diagnosticKey(severity: string, file: string, line: string, col: string, message: string): string {
	return `${severity} ${file}:${line}:${col} ${firstLine(message)}`;
}

function isDiagnosticHeader(line: string): boolean {
	return line.startsWith("error: ") || line.startsWith("warning: ") || line.startsWith("graph error: ");
}

// A build's diagnostics read back from its rendered stderr, so this oracle shares no code with the
// compiler's own recording of them.
function renderedDiagnostics(text: string): string[] {
	const keys: string[] = [];
	const lines = text.split("\n");
	for (let i = 0; i < lines.length; i += 1) {
		const line = lines[i];
		if (!isDiagnosticHeader(line)) continue;
		const colon = line.startsWith("graph error: ") ? -1 : line.indexOf(": ");
		const severity = line.startsWith("warning: ") ? "warning" : "error";
		const message = colon < 0 ? line : line.slice(colon + 2, line.length);
		let where = "";
		for (let j = i + 1; j < lines.length && lines[j] != "" && !isDiagnosticHeader(lines[j]); j += 1) {
			if (lines[j].startsWith("  --> ")) {
				where = lines[j].slice(6, lines[j].length);
				break;
			}
		}
		const parts = where.split(":");
		let lineNo = "0";
		let col = "0";
		if (parts.length >= 3 && isDigits(parts[parts.length - 1]) && isDigits(parts[parts.length - 2])) {
			col = parts.pop()!;
			lineNo = parts.pop()!;
		} else if (parts.length >= 2 && isDigits(parts[parts.length - 1])) {
			lineNo = parts.pop()!;
		}
		keys.push(diagnosticKey(severity, parts.join(":"), lineNo, col, message));
	}
	return keys;
}

// Each warm build's diagnostics, indexed by build number, from its build.done or build.failed event.
// The verify mode's own report of a difference is left out: it is the verdict under test.
function diagnosticsPerBuild(eventsPath: string): HashMap<int32, string[]> {
	const builds = new HashMap<int32, string[]>();
	for (const line of read(eventsPath).split("\n")) {
		if (!line.contains("\"event\":\"build.done\"") && !line.contains("\"event\":\"build.failed\"")) continue;
		const parsed = parseJson(line);
		if (!parsed.ok) {
			console.log(`FAIL icRunner: ${eventsPath}: an event is not JSON: ${line}`);
			exit(1);
		}
		const list = getDynamicField(parsed.value, "diagnostics");
		const keys: string[] = [];
		for (let i = 0; i < length(list); i += 1) {
			const d = at(list, i);
			const message = asString(getDynamicField(d, "message"));
			if (message.startsWith("internal: incremental verify")) continue;
			keys.push(diagnosticKey(asString(getDynamicField(d, "severity")), asString(getDynamicField(d, "file")), `${asInt32(getDynamicField(d, "line"))}`, `${asInt32(getDynamicField(d, "col"))}`, message));
		}
		builds.set(asInt32(getDynamicField(parsed.value, "build")), keys);
	}
	return builds;
}

function materialize(work: string, state: HashMap<string, string>, everWritten: HashSet<string>): void {
	for (const f of everWritten) {
		if (!state.has(f) && exists(`${work}/${f}`)) remove(`${work}/${f}`);
	}
	for (const [f, text] of state) put(`${work}/${f}`, text);
}

function verifyVerdict(log: string, build: int32): string {
	const head = `watch: verify build ${build}`;
	for (const line of log.split("\n")) {
		if (line.startsWith(`${head}:`)) return "equal";
		if (line.startsWith(`${head} differs:`)) return line.slice(head.length + 1, line.length);
	}
	return "";
}

// One count per build the flows file records, each build's rows starting at its phase.setup row; 0 when a build has no such tally.
function tallyPerBuild(path: string, name: string): int32[] {
	const counts: int32[] = [];
	if (!exists(path)) return counts;
	for (const line of read(path).split("\n")) {
		const f = line.split("\t");
		if (f.length != 4) continue;
		if (f[1] == "phase.setup" && f[2] == "ms") counts.push(0);
		else if (f[1] == name && f[2] == "count" && counts.length > 0) counts[counts.length - 1] = parseInt(f[3]) as int32;
	}
	return counts;
}

function emittedDiffers(warmDir: string, coldDir: string): boolean {
	const warmFiles = cFilesIn(warmDir);
	const coldFiles = cFilesIn(coldDir);
	if (warmFiles.join(",") != coldFiles.join(",")) return true;
	for (const f of coldFiles) {
		if (read(`${warmDir}/${f}`) != read(`${coldDir}/${f}`)) return true;
	}
	return false;
}

function runCase(name: string, steps: IcStep[], verify: boolean): CaseFailure {
	const fail = new CaseFailure();
	const dir = `${TMP}/${name.replace(".txt", "")}`;
	removeAll(dir);
	const work = `${dir}/work`;
	ensureDir(work);

	const everWritten = new HashSet<string>();
	for (const s of steps) for (const f of s.writes.keys()) everWritten.add(f);
	let replay = "";
	for (let k = 1; k < steps.length; k += 1) {
		const pairs: string[] = [];
		for (const [f, text] of steps[k].writes) {
			put(`${dir}/steps/${k}/${f}`, text);
			pairs.push(`${dir}/steps/${k}/${f} ${f}`);
		}
		if (steps[k].attrs.has("env")) pairs.push(`env ${steps[k].attrs.get("env")!}`);
		if (steps[k].attrs.has("define")) pairs.push(`define ${steps[k].attrs.get("define")!}`);
		if (pairs.length == 0) {
			fail.reasons.push(`step ${k + 1} (line ${steps[k].line}) writes no file`);
			return fail;
		}
		replay = replay + pairs.join(" ") + "\n";
	}
	put(`${dir}/replay.txt`, replay);

	const state = new HashMap<string, string>();
	for (const [f, text] of steps[0].writes) state.set(f, text);
	materialize(work, state, everWritten);
	env.set("MSC_CACHE_DIR", `${dir}/warmCache`);
	if (verify) env.set("MSC_IC_VERIFY", "1");
	applyStepEnv(steps[0]);
	const flowsFile = `${dir}/flows.tsv`;
	const countsFlows = steps.some((s: IcStep): boolean => s.attrs.has("elision-walked") || s.attrs.has("parsed") || s.attrs.has("vmonly-walked") || s.attrs.has("core-emitted") || s.attrs.has("raises-walked"));
	if (countsFlows) env.set("MSC_FLOWS", flowsFile);
	sharedStoreOn();
	const watched = timed(`${name} watch`, ["build", "main.ms", "--hcr", `--watch-replay=${dir}/replay.txt`, "--emit=c", `--events=${dir}/events.jsonl`, ...defineArgs(steps, 0)], work);
	sharedStoreOff();
	env.delete("MSC_IC_VERIFY");
	env.delete("MSC_FLOWS");
	const walkedPerBuild = countsFlows ? tallyPerBuild(flowsFile, "typeOnly.walked") : [] as int32[];
	const parsedPerBuild = countsFlows ? tallyPerBuild(flowsFile, "load.parse") : [] as int32[];
	const vmOnlyPerBuild = countsFlows ? tallyPerBuild(flowsFile, "vmOnly.walked") : [] as int32[];
	const coreEmittedPerBuild = countsFlows ? tallyPerBuild(flowsFile, "emit.coreModules") : [] as int32[];
	const raisesPerBuild = countsFlows ? tallyPerBuild(flowsFile, "raises.walked") : [] as int32[];
	const statuses: WarmStatus[] = [];
	const warmLogs: string[] = [];
	let log = "";
	for (const line of both(watched).split("\n")) {
		if (line.startsWith("watch: build ")) {
			statuses.push(parseStatus(line.trim()));
			warmLogs.push(log);
			log = "";
		} else {
			log += line + "\n";
		}
	}
	if (statuses.length != steps.length) {
		fail.reasons.push(`the warm session reported ${statuses.length} builds for ${steps.length} steps:\n${both(watched)}`);
		return fail;
	}

	const debug = `${work}/out/debug`;
	const warmDiagnostics = diagnosticsPerBuild(`${dir}/events.jsonl`);
	const keys = stepStateKeys(steps);
	const colds: ExecFileResult[] = [];
	const runs = new HashMap<int32, ExecFileResult>();
	for (let k = 0; k < steps.length; k += 1) {
		const step = steps[k];
		const where = `step ${k + 1} (line ${step.line})`;
		if (k > 0) for (const [f, text] of step.writes) state.set(f, text);
		materialize(work, state, everWritten);
		for (const f of cFilesIn(debug)) remove(`${debug}/${f}`);
		applyStepEnv(step);
		const first = keys.indexOf(keys[k]) as int32;
		const same = first < k ? first : -1;
		if (same >= 0) for (const f of cFilesIn(`${dir}/cold${same}`)) put(`${debug}/${f}`, read(`${dir}/cold${same}/${f}`));
		const cold = same >= 0 ? colds[same] : onStore(`${dir}/coldCache${k}`, `${name} step${k + 1} cold`, ["build", "main.ms", "--hcr", "--emit=c", ...defineArgs(steps, k)], work);
		colds.push(cold);
		for (const f of cFilesIn(debug)) put(`${dir}/cold${k}/${f}`, read(`${debug}/${f}`));
		if (SEGMENTS_TARGET != "js") {
			put(`${dir}/cold${k}.txt`, `${succeeded(cold) ? "1" : "0"}${both(cold)}`);
			keptColds.add(`${name}:${k}`);
		}
		const warm = statuses[k];
		if (k > 0 && warm.label == "rebuilt") console.log(`     ${name} ${where}: ${lineWith(warmLogs[k], "watch: rebuilding from scratch:")}`);
		if (warm.label != "failed") {
			const names = recheckedPerBuild(`${dir}/events.jsonl`, work);
			const done = statuses.slice(0, k).filter((s: WarmStatus): boolean => s.label != "failed").length;
			if (done < names.length) warm.text = `${warm.text} rechecked [${names[done].join(" ")}]`;
		}

		const coldKeys = renderedDiagnostics(both(cold));
		const warmKeys = warmDiagnostics.has(k) ? warmDiagnostics.get(k)! : [] as string[];
		const diagnosticsDiffer = warmKeys.join("\n") != coldKeys.join("\n");
		if (diagnosticsDiffer && (warm.label != "failed" || step.attrs.has("fails"))) {
			fail.reasons.push(`${where}: diagnostics differ from a cold build:\nwarm:\n${warmKeys.join("\n")}\ncold:\n${coldKeys.join("\n")}`);
		}
		if (verify && step.attrs.has("fails")) {
			const said = verifyVerdict(warmLogs[k], k);
			if (said == "") fail.verifyReasons.push(`${where}: the warm session printed no verify result for the failed build ${k}`);
			if (said == "equal" && diagnosticsDiffer) fail.verifyReasons.push(`${where}: verify passed a failed build whose diagnostics differ from a cold build`);
			if (said.startsWith("differs") && !diagnosticsDiffer) fail.verifyReasons.push(`${where}: verify reported a difference a cold build does not show: ${said}`);
		}
		if (step.attrs.has("fails")) {
			const want = step.attrs.get("fails")!;
			if (succeeded(cold) || !both(cold).contains(want)) fail.reasons.push(`${where}: the cold build should fail with '${want}':\n${both(cold)}`);
			if (warm.label != "failed") fail.reasons.push(`${where}: the warm build should fail: ${warm.text}`);
			continue;
		}
		if (!succeeded(cold)) {
			fail.reasons.push(`${where}: the cold build failed:\n${both(cold)}`);
			continue;
		}
		if (verify) {
			const said = verifyVerdict(warmLogs[k], k);
			const differs = emittedDiffers(`${debug}/watch${k}`, debug) || diagnosticsDiffer;
			if (said == "" && warm.label != "failed") fail.verifyReasons.push(`${where}: the warm session printed no verify result for build ${k}`);
			if (said == "equal" && differs) fail.verifyReasons.push(`${where}: verify passed a build whose C differs from a cold build`);
			if (said.startsWith("differs") && !differs) fail.verifyReasons.push(`${where}: verify reported a difference a cold build does not show: ${said}`);
		}
		if (warm.label == "failed") {
			fail.reasons.push(`${where}: the warm build failed: ${warm.text}\n${warmLogs[k]}${watched.errorOutput}`);
			continue;
		}
		const warmFiles = cFilesIn(`${debug}/watch${k}`);
		const coldFiles = cFilesIn(debug);
		if (coldFiles.length == 0) fail.reasons.push(`${where}: the cold build wrote no C to ${debug}, so nothing was compared`);
		if (warmFiles.join(",") != coldFiles.join(",")) {
			fail.reasons.push(`${where}: warm emitted [${warmFiles.join(", ")}], cold [${coldFiles.join(", ")}]`);
		}
		for (const f of coldFiles) {
			if (warmFiles.includes(f) && read(`${debug}/watch${k}/${f}`) != read(`${debug}/${f}`)) {
				fail.reasons.push(`${where}: ${f} differs from a cold build (diff ${debug}/watch${k}/${f} ${debug}/${f})`);
			}
		}

		if (k > 0) {
			if (warm.label == "rebuilt" && !step.attrs.has("rebuilt")) fail.reasons.push(`${where}: the warm session fell back to a full rebuild: ${warm.text}`);
			if (warm.label != "rebuilt" && step.attrs.has("rebuilt")) fail.reasons.push(`${where}: declared rebuilt, stayed warm: ${warm.text}`);
			const edited = step.writes.size;
			if (step.attrs.has("noop") && (warm.checked != 0 || warm.lowered != 0)) fail.reasons.push(`${where}: a no-op edit rechecked or relowered: ${warm.text}`);
			if (step.attrs.has("body-edit") && warm.checked != edited) fail.reasons.push(`${where}: a body edit of ${edited} module(s) rechecked ${warm.checked}: ${warm.text}`);
			if (step.attrs.has("iface-edit") && warm.checked < 2) fail.reasons.push(`${where}: an interface edit reached no importer: ${warm.text}`);
			if (step.attrs.has("modules") && `${warm.checked}` != step.attrs.get("modules")!) fail.reasons.push(`${where}: rechecked ${warm.checked}, declared ${step.attrs.get("modules")!}: ${warm.text}`);
			if (step.attrs.has("rechecked") && !warm.text.endsWith(`rechecked [${step.attrs.get("rechecked")!}]`)) fail.reasons.push(`${where}: declared rechecked [${step.attrs.get("rechecked")!}]: ${warm.text}`);
			if (step.attrs.has("lowered") && `${warm.lowered}` != step.attrs.get("lowered")!) fail.reasons.push(`${where}: relowered ${warm.lowered}, declared ${step.attrs.get("lowered")!}: ${warm.text}`);
		}

		if (step.attrs.has("elision-walked")) {
			const walked = k < walkedPerBuild.length ? `${walkedPerBuild[k]}` : "no row";
			if (walked != step.attrs.get("elision-walked")!) fail.reasons.push(`${where}: import elision walked ${walked} module trees, declared ${step.attrs.get("elision-walked")!}`);
		}

		if (step.attrs.has("parsed")) {
			const parsed = k < parsedPerBuild.length ? `${parsedPerBuild[k]}` : "no row";
			if (parsed != step.attrs.get("parsed")!) fail.reasons.push(`${where}: the loader parsed ${parsed} modules, declared ${step.attrs.get("parsed")!}`);
		}

		if (step.attrs.has("vmonly-walked")) {
			const walked = k < vmOnlyPerBuild.length ? `${vmOnlyPerBuild[k]}` : "no row";
			if (walked != step.attrs.get("vmonly-walked")!) fail.reasons.push(`${where}: the vm-only pass walked ${walked} module trees, declared ${step.attrs.get("vmonly-walked")!}`);
		}

		if (step.attrs.has("core-emitted")) {
			const emitted = k < coreEmittedPerBuild.length ? `${coreEmittedPerBuild[k]}` : "no row";
			if (emitted != step.attrs.get("core-emitted")!) fail.reasons.push(`${where}: the warm build emitted ${emitted} core units again, declared ${step.attrs.get("core-emitted")!}`);
		}

		if (step.attrs.has("raises-walked")) {
			const walked = k < raisesPerBuild.length ? `${raisesPerBuild[k]}` : "no row";
			if (walked != step.attrs.get("raises-walked")!) fail.reasons.push(`${where}: the raise inference walked ${walked} module trees, declared ${step.attrs.get("raises-walked")!}`);
		}

		if (step.attrs.has("expect")) {
			const want = step.attrs.get("expect")!.replaceAll("\\n", "\n").trim();
			const ran = same >= 0 && runs.has(same) ? runs.get(same)! : onStore(`${dir}/runCache${k}`, `${name} step${k + 1} run`, ["run", ...defineArgs(steps, k), "main.ms"], work);
			runs.set(k, ran);
			if (!succeeded(ran) || ran.output.trim() != want) fail.reasons.push(`${where}: expected '${want}', the program printed:\n${both(ran)}`);
		}
	}
	return fail;
}

const STD_UNIT_CHECK = "stdUnit";
const STD_UNIT_ENV = ["MSC_NO_GLOBAL_CACHE", "MSC_GLOBAL_CACHE_DIR", "MSC_CACHE_DIR", "MSC_NO_STD_UNIT", "MSC_IC_VERIFY"];
const FOREIGN_UNIT = "[miss: a foreign or mismatched unit]x1";

const UNIT_PROGRAM_A = [
	"class Counter {",
	"\tcount: int32 = 0;",
	"\tbump(by: int32): int32 {",
	"\t\tthis.count += by;",
	"\t\treturn this.count;",
	"\t}",
	"}",
	"const scores = new Map<string, int32>();",
	"scores.set(\"a\", 1);",
	"const doubled = [1, 2, 3].map((n: int32): int32 => n * 2);",
	"const counter = new Counter();",
	"console.log(`${doubled.join(\",\")} ${scores.get(\"a\") ?? 0} ${counter.bump(2)}`);",
	"",
].join("\n");

const UNIT_PROGRAM_B = [
	"class Greeter {",
	"\tname: string;",
	"\tconstructor(name: string) {",
	"\t\tthis.name = name;",
	"\t}",
	"\tgreet(): string {",
	"\t\treturn `hi ${this.name}`;",
	"\t}",
	"}",
	"const ages = new Map<string, int32>();",
	"ages.set(\"b\", 2);",
	"const names = [\"x\", \"y\"].map((s: string): string => s.toUpperCase());",
	"const view = new Uint8Array(new ArrayBuffer(4), 1);",
	"console.log(`${new Greeter(names[0]).greet()} ${ages.size} ${view.length}`);",
	"",
].join("\n");

function restoreEnv(name: string, previous: string): void {
	if (previous == "") env.delete(name);
	else env.set(name, previous);
}

function lineWith(text: string, marker: string): string {
	for (const line of text.split("\n")) {
		if (line.contains(marker)) return line.trim();
	}
	return "";
}

function unitEvidence(r: ExecFileResult): string {
	const lines: string[] = [`exit ${r.exitCode}`];
	for (const line of both(r).split("\n")) {
		const t = line.trim();
		if (t.startsWith("stdUnit: ") || t.startsWith("verify: ") || t.startsWith("watch: ") || t.contains("error") || t.contains("internal")) lines.push(t);
	}
	return lines.join("\n");
}

function stdUnitFiles(cache: string): string[] {
	const found: string[] = [];
	const base = `${cache}/stdunit`;
	if (!exists(base)) return found;
	for (const e of readDir(base)) {
		if (!e.endsWith("/")) continue;
		const dir = `${base}/${e.slice(0, e.length - 1)}`;
		for (const f of readDir(dir)) {
			if (f.endsWith(".su")) found.push(`${dir}/${f}`);
		}
	}
	return found;
}

function unitBuild(work: string, localCache: string, unit: boolean, verify: boolean): ExecFileResult {
	env.set("MSC_CACHE_DIR", localCache);
	if (unit) env.delete("MSC_NO_STD_UNIT");
	else env.set("MSC_NO_STD_UNIT", "1");
	if (verify) env.set("MSC_IC_VERIFY", "1");
	else env.delete("MSC_IC_VERIFY");
	return execFileResult(MSC, ["build", "main.ms", "--force", "--emit=c", "--time"], work);
}

function checkUnitStep(step: string, r: ExecFileResult, state: string, note: string, reasons: string[]): string {
	const unit = lineWith(both(r), "stdUnit: ");
	const verified = lineWith(both(r), "verify: ");
	const problems: string[] = [];
	if (!succeeded(r)) problems.push("the build failed");
	if (!verified.contains(" C units and ") || !verified.endsWith(" diagnostics equal a cold build")) problems.push("no 'verify: N C units and M diagnostics equal a cold build' line");
	if (!unit.contains(`state=${state} `)) problems.push(`the unit state is not ${state}`);
	if (note != "" && !unit.contains(note)) problems.push(`the unit notes lack '${note}'`);
	if (problems.length > 0) reasons.push(`${step}: ${problems.join("; ")}:\n${unitEvidence(r)}`);
	return unit;
}

function comptimeRead(exported: string, name: string, file: string): string {
	return `import { readFile } from "std/fs";\n\n${exported}const ${name}: string = @comptime {\n\tconst r = readFile("${file}");\n\tif (!r.ok) return "missing";\n\treturn r.value;\n};\n`;
}

function runStdUnitSteps(dir: string, cache: string, project: string, reasons: string[]): void {
	const a = `${project}/a`;
	const b = `${project}/b`;
	checkUnitStep("step 1 (first build, fresh global cache)", unitBuild(a, `${dir}/localCache1`, true, true), "written", "[miss: no unit]x1", reasons);
	const units = stdUnitFiles(cache);
	if (units.length != 1) {
		reasons.push(`step 1 (first build, fresh global cache): ${units.length} units under ${cache}/stdunit, expected 1: [${units.join(", ")}]`);
		return;
	}
	const path = units[0];

	const hit = checkUnitStep("step 2 (second program, same project)", unitBuild(b, `${dir}/localCache2`, true, true), "hit", "", reasons);
	if (hit.contains(" [")) reasons.push(`step 2 (second program, same project): a hit carries notes:\n${hit}`);

	const changed = flippedBooleanRows(read(path));
	if (changed == "") {
		reasons.push("step 2c (unit payload integrity): no true boolean row to flip without changing its width");
		return;
	}
	put(path, changed);
	checkUnitStep("step 2c (unit payload integrity)", unitBuild(a, `${dir}/localCache2c`, true, true), "written", "[miss: the unit payload checksum does not match]x1", reasons);
	checkUnitStep("step 2d (healed unit)", unitBuild(b, `${dir}/localCache2d`, true, true), "hit", "", reasons);

	const loose = `${dir}/loose`;
	put(`${loose}/one/main.ms`, UNIT_PROGRAM_A);
	put(`${loose}/two/main.ms`, UNIT_PROGRAM_B);
	checkUnitStep("step 2a (a program with no build.ms)", unitBuild(`${loose}/one`, `${dir}/localCache2a`, true, true), "written", "[miss: no unit]x1", reasons);
	checkUnitStep("step 2a (a program with no build.ms in another directory)", unitBuild(`${loose}/two`, `${dir}/localCache2a2`, true, true), "hit", "", reasons);
	if (stdUnitFiles(cache).length != 2) reasons.push(`step 2a: ${stdUnitFiles(cache).length} units under ${cache}/stdunit, expected one for the build.ms project and one shared by the two directories without one`);

	const c = `${project}/c`;
	put(`${c}/first.txt`, "a");
	put(`${c}/second.txt`, "b");
	put(`${c}/lib.ms`, comptimeRead("export ", "SECOND", "second.txt"));
	put(`${c}/main.ms`, `${comptimeRead("", "FIRST", "first.txt")}import { SECOND } from "./lib";\n\nconsole.log(FIRST + SECOND);\n`);
	checkUnitStep("step 2b (a compile-time file read in two modules after a hit)", unitBuild(c, `${dir}/localCache2b`, true, true), "hit", "", reasons);

	const whole = read(path);
	const headerEnd = whole.indexOf("\n", whole.indexOf("\n") + 1);
	const torn = whole.slice(0, whole.length / 2);
	if (headerEnd < 0 || torn.length <= headerEnd) {
		reasons.push(`step 3 (torn unit): ${path} holds ${whole.length} characters, too few to tear past its header`);
		return;
	}
	put(path, torn);
	const tornLine = checkUnitStep("step 3 (torn unit)", unitBuild(a, `${dir}/localCache3`, true, true), "written", "[miss: ", reasons);
	if (tornLine.contains("[miss: no unit]") || tornLine.contains(FOREIGN_UNIT)) reasons.push(`step 3 (torn unit): the miss names no decoding problem:\n${tornLine}`);
	if (read(path).length <= torn.length) reasons.push(`step 3 (torn unit): ${path} was not rewritten (${read(path).length} characters, torn ${torn.length})`);

	const rewritten = read(path);
	const first = rewritten.indexOf("\n");
	const second = rewritten.indexOf("\n", first + 1);
	if (first < 0 || second < 0 || rewritten.slice(first + 1, first + 3) != "K\t") {
		reasons.push(`step 4 (foreign key): ${path} has no 'K' key line after its magic`);
		return;
	}
	put(path, rewritten.slice(0, first + 1) + "K\tforeign" + rewritten.slice(second, rewritten.length));
	checkUnitStep("step 4 (foreign key)", unitBuild(b, `${dir}/localCache4`, true, true), "written", FOREIGN_UNIT, reasons);

	const inert = unitBuild(a, `${dir}/localCache5`, false, false);
	if (!succeeded(inert) || !both(inert).contains("preludePack: ")) reasons.push(`step 5 (MSC_NO_STD_UNIT=1): the build failed or printed no --time check lines:\n${unitEvidence(inert)}`);
	if (lineWith(both(inert), "stdUnit: ") != "") reasons.push(`step 5 (MSC_NO_STD_UNIT=1): the unit is not inert:\n${lineWith(both(inert), "stdUnit: ")}`);
}

function mscPath(): string {
	if (MSC.indexOf("/") >= 0) return MSC;
	for (const dir of env.get("PATH").replaceAll(";", ":").split(":")) {
		for (const name of [MSC, `${MSC}.exe`]) {
			if (dir != "" && exists(`${slashes(dir)}/${name}`)) return `${slashes(dir)}/${name}`;
		}
	}
	return "";
}

function installRoot(exe: string): string {
	let base = exe.slice(0, exe.lastIndexOf("/"));
	for (let i = 0; i < 4 && base != ""; i += 1) {
		if (exists(`${base}/std/core/system/index.ms`)) return base;
		base = base.slice(0, base.lastIndexOf("/"));
	}
	return "";
}

function copyTree(from: string, to: string): boolean {
	ensureDir(to);
	for (const e of readDir(from)) {
		if (e.endsWith("/")) {
			const name = e.slice(0, e.length - 1);
			if (!copyTree(`${from}/${name}`, `${to}/${name}`)) return false;
		} else if (!copyFile(`${from}/${e}`, `${to}/${e}`).ok) return false;
	}
	return true;
}

// A unit is keyed by the compiler binary and the source of each module it checked, so a support
// file outside the prelude (a runtime C header) keeps it, and an edit to a prelude module misses it.
function runStdUnitSupportSteps(dir: string, reasons: string[]): void {
	const exe = mscPath();
	const root = exe == "" ? "" : installRoot(exe);
	if (root == "") {
		reasons.push(`step 6 (support trees): no std tree beside ${MSC}`);
		return;
	}
	const home = `${dir}/home`;
	const homeExe = `${home}/${exe.slice(exe.lastIndexOf("/") + 1, exe.length)}`;
	if (!copyTree(`${root}/std`, `${home}/std`) || !copyTree(`${root}/runtime`, `${home}/runtime`) || !copyFile(exe, homeExe).ok) {
		reasons.push(`step 6 (support trees): cannot copy ${root} to ${home}`);
		return;
	}
	chmod(homeExe, 0o755);
	const work = `${dir}/support`;
	put(`${work}/main.ms`, UNIT_PROGRAM_A);
	const build = (localCache: string): ExecFileResult => {
		env.set("MSC_CACHE_DIR", localCache);
		env.delete("MSC_NO_STD_UNIT");
		env.set("MSC_IC_VERIFY", "1");
		return execFileResult(homeExe, ["build", "main.ms", "--force", "--emit=c", "--time"], work);
	};
	checkUnitStep("step 6 (a copied compiler, first build)", build(`${dir}/localCache6`), "written", "[miss: no unit]x1", reasons);
	put(`${home}/runtime/unitProbe.h`, "// a header no prelude module reads\n");
	checkUnitStep("step 7 (a runtime file outside the prelude added)", build(`${dir}/localCache7`), "hit", "", reasons);
	const system = `${home}/std/core/system/index.ms`;
	put(system, `${read(system)}\n// an edit to a prelude module\n`);
	checkUnitStep("step 8 (a prelude module edited)", build(`${dir}/localCache8`), "written", "[miss: no unit]x1", reasons);

	const watchWork = `${dir}/watch`;
	put(`${watchWork}/main.ms`, UNIT_PROGRAM_A);
	env.set("MSC_CACHE_DIR", `${dir}/localCache9seed`);
	env.delete("MSC_IC_VERIFY");
	const seeded = execFileResult(homeExe, ["build", "main.ms", "--hcr", "--force", "--emit=c", "--time"], watchWork);
	if (!succeeded(seeded) || !lineWith(both(seeded), "stdUnit: ").contains("state=written ")) {
		reasons.push(`step 9 (a one-shot --hcr build): no unit written:\n${unitEvidence(seeded)}`);
		return;
	}
	put(`${dir}/watchSteps/main.ms`, UNIT_PROGRAM_A.replace("counter.bump(2)", "counter.bump(3)"));
	put(`${dir}/watchSteps/system.ms`, `${read(system)}\n// a second edit to a prelude module\n`);
	put(`${dir}/watchReplay.txt`, `${dir}/watchSteps/main.ms main.ms\n${dir}/watchSteps/system.ms ${system}\n`);
	env.set("MSC_CACHE_DIR", `${dir}/localCache9`);
	env.set("MSC_IC_VERIFY", "1");
	const watched = execFileResult(homeExe, ["build", "main.ms", "--hcr", `--watch-replay=${dir}/watchReplay.txt`, "--emit=c", "--time"], watchWork);
	const session = both(watched);
	const problems: string[] = [];
	if (!succeeded(watched)) problems.push("the session failed");
	if (!lineWith(session, "stdUnit: ").contains("state=hit ")) problems.push("step 9: the first build of the session did not load the unit");
	for (let k = 0; k < 3; k += 1) {
		if (!lineWith(session, `watch: verify build ${k}: `).endsWith(" diagnostics equal a cold build")) problems.push(`build ${k} has no 'diagnostics equal a cold build' verdict`);
	}
	if (!lineWith(session, "watch: build 1 ").startsWith("watch: build 1 built ")) problems.push("step 9: the build after a program edit did not stay warm");
	if (!lineWith(session, "watch: rebuilding from scratch: ").endsWith(" of the prelude changed")) problems.push("step 10: a prelude module edited under the session did not rebuild it from scratch");
	if (!lineWith(session, "watch: build 2 ").startsWith("watch: build 2 rebuilt ")) problems.push("step 10: the build after the prelude edit is not a rebuild");
	if (problems.length > 0) reasons.push(`steps 9-10 (a watch session after a hit; a prelude module edited under it): ${problems.join("; ")}:\n${unitEvidence(watched)}`);

	env.set("MSC_GLOBAL_CACHE_DIR", `${dir}/emptyStoreCache`);
	env.delete("MSC_IC_VERIFY");
	const store = `${dir}/emptyStore`;
	put(`${store}/main.ms`, UNIT_PROGRAM_A);
	put(`${dir}/emptyStoreSteps/main.ms`, UNIT_PROGRAM_A.replace("counter.bump(2)", "counter.bump(3)"));
	put(`${dir}/emptyStoreReplay.txt`, `${dir}/emptyStoreSteps/main.ms main.ms\n`);
	const watchSession = (localCache: string): ExecFileResult => {
		env.set("MSC_CACHE_DIR", localCache);
		return execFileResult(homeExe, ["build", "main.ms", "--hcr", `--watch-replay=${dir}/emptyStoreReplay.txt`, "--emit=c", "--time"], store);
	};
	const firstSession = watchSession(`${dir}/localCache11a`);
	if (!succeeded(firstSession) || !lineWith(both(firstSession), "stdUnit: ").contains("state=written ")) {
		reasons.push(`step 11 (a watch session on an empty store): no unit written:\n${unitEvidence(firstSession)}`);
		return;
	}
	put(`${store}/main.ms`, UNIT_PROGRAM_A);
	const secondSession = watchSession(`${dir}/localCache11b`);
	if (!succeeded(secondSession) || !lineWith(both(secondSession), "stdUnit: ").contains("state=hit ")) {
		reasons.push(`step 12 (a second watch session on that store): the unit was not loaded:\n${unitEvidence(secondSession)}`);
		return;
	}
	const debugDir = `${store}/out/debug`;
	const differ: string[] = [];
	const sources = [UNIT_PROGRAM_A, UNIT_PROGRAM_A.replace("counter.bump(2)", "counter.bump(3)")];
	for (let k = 0; k < 2; k += 1) {
		put(`${store}/main.ms`, sources[k]);
		for (const f of cFilesIn(debugDir)) remove(`${debugDir}/${f}`);
		env.set("MSC_CACHE_DIR", `${dir}/localCache12cold${k}`);
		env.set("MSC_NO_STD_UNIT", "1");
		const cold = execFileResult(homeExe, ["build", "main.ms", "--hcr", "--emit=c"], store);
		env.delete("MSC_NO_STD_UNIT");
		const coldFiles = cFilesIn(debugDir);
		const warmFiles = cFilesIn(`${debugDir}/watch${k}`);
		if (!succeeded(cold) || coldFiles.length == 0) differ.push(`build ${k}: the cold build failed or wrote no C`);
		if (warmFiles.join(",") != coldFiles.join(",")) differ.push(`build ${k}: ${warmFiles.length} C files in the session, ${coldFiles.length} cold`);
		for (const f of coldFiles) {
			if (warmFiles.includes(f) && read(`${debugDir}/watch${k}/${f}`) != read(`${debugDir}/${f}`)) differ.push(`build ${k}: ${f}`);
		}
	}
	if (differ.length > 0) reasons.push(`step 12 (a second watch session on that store): C differs from a cold build: ${differ.slice(0, 8).join(", ")}`);
}

function runStdUnitCheck(): string[] {
	const reasons: string[] = [];
	const dir = `${TMP}/${STD_UNIT_CHECK}`;
	removeAll(dir);
	const cache = `${dir}/globalCache`;
	const project = `${dir}/project`;
	put(`${project}/build.ms`, "const config = {};\nexport default config;\n");
	put(`${project}/a/main.ms`, UNIT_PROGRAM_A);
	put(`${project}/b/main.ms`, UNIT_PROGRAM_B);
	const saved: string[] = [];
	for (const name of STD_UNIT_ENV) saved.push(env.get(name));
	env.delete("MSC_NO_GLOBAL_CACHE");
	env.set("MSC_GLOBAL_CACHE_DIR", cache);
	runStdUnitSteps(dir, cache, project, reasons);
	env.set("MSC_GLOBAL_CACHE_DIR", `${dir}/supportCache`);
	runStdUnitSupportSteps(dir, reasons);
	for (let i = 0; i < STD_UNIT_ENV.length; i += 1) restoreEnv(STD_UNIT_ENV[i], saved[i]);
	return reasons;
}

const VERIFY_CLI_CHECK = "verifyCli";

function runVerifyCliCheck(): string[] {
	const reasons: string[] = [];
	const dir = `${TMP}/${VERIFY_CLI_CHECK}`;
	removeAll(dir);
	ensureDir(dir);
	put(`${dir}/main.ms`, 'import { appendFile } from "std/fs";\nimport { argv } from "std/process";\nif (!appendFile("ran.txt", "once\\n").ok) throw new Error("write failed");\nconsole.log(`executed: ${argv.slice(1).join("|")}`);\n');
	put(`${dir}/bad.ms`, 'const n: int32 = "bad";\nconsole.log(n);\n');
	const savedVerify = env.get("MSC_IC_VERIFY");
	const savedCache = env.get("MSC_CACHE_DIR");
	env.set("MSC_IC_VERIFY", "1");
	env.set("MSC_CACHE_DIR", `${dir}/cache`);
	const built = execFileResult(MSC, ["build", "--force", "main.ms"], dir);
	if (!succeeded(built) || !both(built).includes("diagnostics equal a cold build")) {
		reasons.push(`build without --emit=c: ${both(built)}`);
	}
	if (exists(`${dir}/ran.txt`)) reasons.push("a verified build ran the program");
	const suffixes: string[][] = [["cold-verify-arg"], ["--", "cold-verify-arg"]];
	for (const suffix of suffixes) {
		if (exists(`${dir}/ran.txt`)) remove(`${dir}/ran.txt`);
		const ran = execFileResult(MSC, ["run", "--force", "main.ms", ...suffix], dir);
		if (!succeeded(ran) || !both(ran).includes("diagnostics equal a cold build")) {
			reasons.push(`run with [${suffix.join("|")}]: ${both(ran)}`);
		}
		if (!both(ran).split("\n").includes(`executed: ${suffix.join("|")}`)) reasons.push(`run lost its program arguments: ${both(ran)}`);
		if (read(`${dir}/ran.txt`) != "once\n") reasons.push("a verified run did not run the program exactly once");
	}
	const failed = execFileResult(MSC, ["build", "bad.ms"], dir);
	if (succeeded(failed) || !both(failed).includes("diagnostics equal a failed cold build")) {
		reasons.push(`failed build: ${both(failed)}`);
	}
	restoreEnv("MSC_IC_VERIFY", savedVerify);
	restoreEnv("MSC_CACHE_DIR", savedCache);
	return reasons;
}

const SEGMENTS_CHECK = "segments";
const SEGMENT_EVIDENCE_CHECK = "segmentEvidence";

function segmentFailure(where: string, warm: ExecFileResult, cold: ExecFileResult): string {
	return `${where}: the build with segments ${succeeded(warm) ? "passed" : "failed"}, the cold build ${succeeded(cold) ? "passed" : "failed"}:\nwith segments: started=${warm.started} pipeOk=${warm.pipeOk} exit=${warm.exitCode} signal=${warm.signal} errno=${warm.startErrno}\n${both(warm)}\ncold: started=${cold.started} pipeOk=${cold.pipeOk} exit=${cold.exitCode} signal=${cold.signal} errno=${cold.startErrno}\n${both(cold)}`;
}

function runSegmentEvidenceCheck(): string[] {
	const warm: ExecFileResult = { started: true, pipeOk: true, exitCode: 0, signal: 0, output: "warm-out\n", errorOutput: "warm-err\n", startErrno: 0 };
	const cold: ExecFileResult = { started: true, pipeOk: false, exitCode: 23, signal: 9, output: "cold-out\n", errorOutput: "cold-err\n", startErrno: 5 };
	const report = segmentFailure("evidence pin", warm, cold);
	const required = [
		"with segments: started=true pipeOk=true exit=0 signal=0 errno=0\nwarm-out\nwarm-err\n",
		"cold: started=true pipeOk=false exit=23 signal=9 errno=5\ncold-out\ncold-err\n",
	];
	const reasons: string[] = [];
	for (const part of required) {
		if (!report.includes(part)) reasons.push(`missing process evidence: ${part}`);
	}
	return reasons;
}

const SEGMENTS_TARGET = env.get("IC_SEGMENTS_TARGET");
if (SEGMENTS_TARGET != "" && SEGMENTS_TARGET != "c" && SEGMENTS_TARGET != "js") {
	console.log(`FAIL icRunner: unknown IC_SEGMENTS_TARGET ${SEGMENTS_TARGET}`);
	exit(1);
}

class SegmentTotals {
	steps: int32 = 0;
	restored: int32 = 0;
	written: int32 = 0;
}

function segmentCount(log: string, field: string): int32 {
	const line = lineWith(log, "segments:");
	const at = line.indexOf(`${field}=`);
	if (at < 0) return 0;
	let end = at + field.length + 1;
	while (end < line.length && isDigits(line.charAt(end))) end += 1;
	return parseInt(line.slice(at + field.length + 1, end)) as int32;
}

function segmentsForModule(cache: string, modulePath: string): string[] {
	const found: string[] = [];
	const base = `${cache}/segments`;
	if (exists(base)) {
		for (const version of readDir(base)) {
			if (!version.endsWith("/")) continue;
			const dir = `${base}/${version.slice(0, version.length - 1)}`;
			for (const file of readDir(dir)) {
				if (!file.endsWith(".seg")) continue;
				const path = `${dir}/${file}`;
				if (read(path).includes(`\nM\t${modulePath}\t`)) found.push(path);
			}
		}
	}
	return found;
}

function evictSegment(cache: string, modulePath: string): string {
	const found = segmentsForModule(cache, modulePath);
	if (found.length != 1) return `cannot evict ${modulePath}: found ${found.length} segments`;
	return remove(found[0]).ok ? "" : `cannot remove ${found[0]}`;
}

function flipSegmentBoolean(cache: string, modulePath: string): string {
	const found = segmentsForModule(cache, modulePath);
	if (found.length != 1) return `cannot flip ${modulePath}: found ${found.length} segments`;
	const changed = flippedBooleanRows(read(found[0]));
	if (changed == "") return `cannot flip ${modulePath}: no true boolean row of the expected width`;
	put(found[0], changed);
	return "";
}

function segmentFiles(dir: string): string[] {
	if (SEGMENTS_TARGET != "js") return cFilesIn(dir);
	return exists(`${dir}/app.js`) ? ["app.js"] : [];
}

function runSegmentsCase(name: string, steps: IcStep[], totals: SegmentTotals): string[] {
	const reasons: string[] = [];
	const dir = `${TMP}/${SEGMENTS_CHECK}${SEGMENTS_TARGET == "js" ? "-js" : ""}/${name.replace(".txt", "")}`;
	removeAll(dir);
	const caseDir = `${TMP}/${name.replace(".txt", "")}`;
	const takesKeptColds = SEGMENTS_TARGET != "js" && keptColds.has(`${name}:0`);
	const work = takesKeptColds ? `${caseDir}/work` : `${dir}/work`;
	if (takesKeptColds) removeAll(work);
	ensureDir(work);
	const debug = `${work}/out/debug`;
	ensureDir(debug);
	const build = SEGMENTS_TARGET == "js"
		? ["build", "main.ms", "--target=js", "--force", "--output=out/debug/app.js"]
		: ["build", "main.ms", "--hcr", "--emit=c"];
	const everWritten = new HashSet<string>();
	for (const s of steps) for (const f of s.writes.keys()) everWritten.add(f);
	const state = new HashMap<string, string>();
	for (let k = 0; k < steps.length; k += 1) {
		const step = steps[k];
		const where = `step ${k + 1} (line ${step.line})`;
		for (const [f, text] of step.writes) state.set(f, text);
		materialize(work, state, everWritten);
		applyStepEnv(step);
		const evicted = step.attrs.get("segments-evict");
		if (evicted != null) {
			const why = evictSegment(`${dir}/globalCache`, `${work}/${evicted}`);
			if (why != "") reasons.push(`${where}: ${why}`);
		}
		const flipped = step.attrs.get("segments-flip-bool");
		if (flipped != null) {
			const why = flipSegmentBoolean(`${dir}/globalCache`, `${work}/${flipped}`);
			if (why != "") reasons.push(`${where}: ${why}`);
		}
		for (const f of segmentFiles(debug)) remove(`${debug}/${f}`);
		env.delete("MSC_NO_GLOBAL_CACHE");
		env.set("MSC_GLOBAL_CACHE_DIR", `${dir}/globalCache`);
		env.set("MSC_SEGMENTS", "1");
		env.set("MSC_CACHE_DIR", `${dir}/segmentCache${k}`);
		const warm = timed(`${name} segments step${k + 1} warm`, [...build, "--time", ...defineArgs(steps, k)], work);
		env.delete("MSC_SEGMENTS");
		env.delete("MSC_GLOBAL_CACHE_DIR");
		env.set("MSC_NO_GLOBAL_CACHE", "1");
		const warmFiles = segmentFiles(debug);
		for (const f of warmFiles) {
			put(`${dir}/segments${k}/${f}`, read(`${debug}/${f}`));
			remove(`${debug}/${f}`);
		}
		const kept = takesKeptColds && keptColds.has(`${name}:${k}`);
		let coldOk = false;
		let coldText = "";
		let coldDir = debug;
		if (kept) {
			const record = read(`${caseDir}/cold${k}.txt`);
			coldOk = record.startsWith("1");
			coldText = record.slice(1, record.length);
			coldDir = `${caseDir}/cold${k}`;
		} else {
			env.set("MSC_CACHE_DIR", `${dir}/coldCache${k}`);
			const cold = timed(`${name} segments step${k + 1} cold`, [...build, ...defineArgs(steps, k)], work);
			coldOk = succeeded(cold);
			coldText = both(cold);
		}
		totals.steps += 1;
		const restored = segmentCount(both(warm), "restored");
		totals.restored += restored;
		totals.written += segmentCount(both(warm), "written");
		const expectedRestored = step.attrs.get("segments-restored");
		if (expectedRestored != null && `${restored}` != expectedRestored) {
			reasons.push(`${where}: restored ${restored} modules, declared ${expectedRestored}; ${lineWith(both(warm), "segments:")}`);
		}
		const warmKeys = renderedDiagnostics(both(warm));
		const coldKeys = renderedDiagnostics(coldText);
		if (warmKeys.join("\n") != coldKeys.join("\n")) reasons.push(`${where}: diagnostics differ from a cold build:\nwith segments:\n${warmKeys.join("\n")}\ncold:\n${coldKeys.join("\n")}`);
		if (succeeded(warm) != coldOk) {
			reasons.push(`${where}: the build with segments ${succeeded(warm) ? "passed" : "failed"}, the cold build ${coldOk ? "passed" : "failed"}:\nwith segments: exit=${warm.exitCode} signal=${warm.signal}\n${both(warm)}\ncold:\n${coldText}`);
			continue;
		}
		if (!coldOk) {
			if (!step.attrs.has("fails")) reasons.push(`${where}: the cold build failed:\n${coldText}`);
			continue;
		}
		const coldFiles = segmentFiles(coldDir);
		if (coldFiles.length == 0) reasons.push(`${where}: the cold build wrote no output to ${coldDir}, so nothing was compared`);
		if (warmFiles.join(",") != coldFiles.join(",")) reasons.push(`${where}: with segments the build emitted [${warmFiles.join(", ")}], cold [${coldFiles.join(", ")}]`);
		for (const f of coldFiles) {
			if (warmFiles.includes(f) && read(`${dir}/segments${k}/${f}`) != read(`${coldDir}/${f}`)) reasons.push(`${where}: ${f} differs from a cold build (diff ${dir}/segments${k}/${f} ${coldDir}/${f}); ${lineWith(both(warm), "segments:")}`);
		}
	}
	if (takesKeptColds) for (let k = 0; k < steps.length; k += 1) removeAll(`${caseDir}/cold${k}`);
	clearStepEnv(steps);
	return reasons;
}

function runSegmentsCheck(caseNames: string[], everyCase: boolean): string[] {
	const reasons: string[] = [];
	const totals = new SegmentTotals();
	for (const name of caseNames) {
		const c = parseCase(`${CASES}/${name}`);
		for (const r of runSegmentsCase(name, c.steps, totals)) reasons.push(`${name.replace(".txt", "")}: ${r}`);
	}
	console.log(`     ${SEGMENTS_CHECK}(${SEGMENTS_TARGET == "" ? "c" : SEGMENTS_TARGET}): ${caseNames.length} cases, ${totals.steps} builds, ${totals.restored} modules restored, ${totals.written} written`);
	if (everyCase && totals.restored == 0) reasons.push("no build restored a module, so the replay compared nothing a segment produced");
	return reasons;
}


const LOWERED_CHECK = "lowered";

class LoweredTotals {
	steps: int32 = 0;
	loaded: int32 = 0;
	transformed: int32 = 0;
}

function loweredCount(log: string, field: string): int32 {
	const line = lineWith(log, "lowered: loaded=");
	const at = line.indexOf(`${field}=`);
	if (at < 0) return 0;
	let end = at + field.length + 1;
	while (end < line.length && isDigits(line.charAt(end))) end += 1;
	return parseInt(line.slice(at + field.length + 1, end)) as int32;
}

function cFilesUnder(dir: string, prefix: string, out: string[]): void {
	if (!exists(dir)) return;
	for (const e of readDir(dir)) {
		if (e.endsWith("/")) cFilesUnder(`${dir}/${e.slice(0, e.length - 1)}`, `${prefix}${e}`, out);
		else if (e.endsWith(".c")) out.push(`${prefix}${e}`);
	}
	out.sort();
}

// After the step's warm build, the same units build the program to objects with a new cache directory and the object store the steps share, so a module whose record holds can only get its object from the store; its stored record must give it without reading its C text, and the program must print what the step expects.
function objectBuildReasons(work: string, dir: string, k: int32, step: IcStep, where: string, danger: boolean, defines: string[]): string[] {
	const reasons: string[] = [];
	env.set("MSC_CACHE_DIR", `${dir}/objectCache${k}`);
	env.set("MSC_GLOBAL_CACHE_DIR", `${dir}/objectStore`);
	env.set("MSC_NO_GLOBAL_CACHE", "");
	env.set("MSC_NO_STD_UNIT", "1");
	const args = ["build", "main.ms", "--time", "--output=objects"];
	if (danger) args.push("--danger");
	const built = timed(`${where} objects`, [...args, ...defines], work);
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	env.delete("MSC_GLOBAL_CACHE_DIR");
	env.delete("MSC_NO_STD_UNIT");
	if (!succeeded(built)) {
		reasons.push(`${where}: the object build with units failed:\n${both(built)}`);
		return reasons;
	}
	const expected = step.attrs.get("emitted-objects");
	if (expected != null) {
		const byRecord: string[] = [];
		for (const line of both(built).split("\n")) {
			if (line.startsWith(`emitted unit: object by record ${work}/`)) byRecord.push(line.slice(`emitted unit: object by record ${work}/`.length, line.length));
		}
		byRecord.sort();
		if (byRecord.join(" ") != expected) reasons.push(`${where}: modules whose object came from their stored record without its C text [${byRecord.join(" ")}], declared [${expected}]; ${lineWith(both(built), "emitted reuse:")}`);
	}
	if (step.attrs.has("expect")) {
		const want = step.attrs.get("expect")!.replaceAll("\\n", "\n").trim();
		const ran = execFileResult(`${work}/objects`, [], work);
		if (!succeeded(ran) || ran.output.trim() != want) reasons.push(`${where}: the object build printed, expected '${want}':\n${both(ran)}`);
	}
	if (exists(`${work}/objects`)) remove(`${work}/objects`);
	return reasons;
}

function loweredCold(dir: string, k: int32, label: string, args: string[], work: string): ExecFileResult {
	env.set("MSC_CACHE_DIR", `${dir}/coldCache${k}`);
	env.set("MSC_LOWER_UNITS", `${dir}/coldUnits${k}`);
	env.set("MSC_LOWER_UNITS_MODE", "rw");
	if (k > 0) sharedStoreOn();
	else sharedStoreOff();
	const cold = timed(label, args, work);
	sharedStoreOff();
	env.delete("MSC_LOWER_UNITS");
	env.delete("MSC_LOWER_UNITS_MODE");
	return cold;
}

// Every step builds in a new process against one units directory that the steps share, and must emit what a units-mode build with no unit present emits.
function runLoweredCase(name: string, steps: IcStep[], danger: boolean, totals: LoweredTotals): string[] {
	const reasons: string[] = [];
	const dir = `${TMP}/${LOWERED_CHECK}${danger ? "-danger" : ""}/${name.replace(".txt", "")}`;
	removeAll(dir);
	const work = `${dir}/work`;
	ensureDir(work);
	const emitted = `${work}/out/${danger ? "release" : "debug"}`;
	const build = ["build", "main.ms", "--emit=c"];
	if (danger) build.push("--danger");
	const everWritten = new HashSet<string>();
	for (const s of steps) for (const f of s.writes.keys()) everWritten.add(f);
	const state = new HashMap<string, string>();
	let watchesAnalysis = false;
	let predictsReuse = false;
	for (const s of steps) if (s.attrs.has("analysed-green")) watchesAnalysis = true;
	for (const s of steps) if (s.attrs.has("analysed-reused") || s.attrs.has("analysed-restart")) predictsReuse = true;
	let buildsObjects = false;
	for (const s of steps) if (s.attrs.has("emitted-objects")) buildsObjects = true;
	env.set("MSC_NO_GLOBAL_CACHE", "1");
	const keys = stepStateKeys(steps);
	const colds: ExecFileResult[] = [];
	for (let k = 0; k < steps.length; k += 1) {
		const step = steps[k];
		const where = `step ${k + 1} (line ${step.line})`;
		for (const [f, text] of step.writes) state.set(f, text);
		materialize(work, state, everWritten);
		applyStepEnv(step);
		removeAll(`${work}/out`);
		env.set("MSC_LOWER_UNITS", `${dir}/units`);
		env.set("MSC_LOWER_UNITS_MODE", step.attrs.has("lowered-mode") ? step.attrs.get("lowered-mode")! : "rw");
		env.set("MSC_LOWER_UNITS_LIST", "1");
		env.set("MSC_LOWER_EMITTED", "1");
		env.set("MSC_LOWER_EMITTED_REUSE", "1");
		env.set("MSC_CACHE_DIR", `${dir}/warmCache${k}`);
		if (watchesAnalysis || predictsReuse) {
			env.set("MSC_LOWER_A", "1");
			env.set("MSC_LOWER_A_CEILING", "1");
		}
		if (predictsReuse) {
			env.set("MSC_LOWER_A_PROBE", "1");
			env.set("MSC_LOWER_A_REUSE", "1");
			if (!step.attrs.has("analysed-restart") && !step.attrs.has("analysed-unverified")) env.set("MSC_LOWER_A_PROBE_VERIFY", "1");
		}
		const broken = step.attrs.get("break-read");
		if (broken != null) {
			const why = breakStoredRead(`${dir}/units`, broken);
			if (why != "") reasons.push(`${where}: break-read ${broken}: ${why}`);
		}
		sharedStoreOn();
		const warm = timed(`${name}${danger ? " danger" : ""} lowered step${k + 1} warm`, [...build, "--time", ...defineArgs(steps, k)], work);
		const warmFiles: string[] = [];
		cFilesUnder(emitted, "", warmFiles);
		for (const f of warmFiles) put(`${dir}/warm${k}/${f}`, read(`${emitted}/${f}`));
		if (buildsObjects) for (const r of objectBuildReasons(work, dir, k, step, where, danger, defineArgs(steps, k))) reasons.push(r);
		env.delete("MSC_LOWER_UNITS");
		env.delete("MSC_LOWER_UNITS_MODE");
		env.delete("MSC_LOWER_UNITS_LIST");
		env.delete("MSC_LOWER_EMITTED");
		env.delete("MSC_LOWER_EMITTED_REUSE");
		env.delete("MSC_LOWER_A");
		env.delete("MSC_LOWER_A_CEILING");
		env.delete("MSC_LOWER_A_PROBE");
		env.delete("MSC_LOWER_A_REUSE");
		env.delete("MSC_LOWER_A_PROBE_VERIFY");
		removeAll(`${work}/out`);
		const same = keys.indexOf(keys[k]);
		if (same < k) {
			const kept: string[] = [];
			cFilesUnder(`${dir}/cold${same}`, "", kept);
			for (const f of kept) put(`${emitted}/${f}`, read(`${dir}/cold${same}/${f}`));
		}
		const cold = same < k ? colds[same] : loweredCold(dir, k, `${name}${danger ? " danger" : ""} lowered step${k + 1} cold`, [...build, ...defineArgs(steps, k)], work);
		colds.push(cold);
		if (same == k && keys.lastIndexOf(keys[k]) > k) {
			const made: string[] = [];
			cFilesUnder(emitted, "", made);
			for (const f of made) put(`${dir}/cold${k}/${f}`, read(`${emitted}/${f}`));
		}
		totals.steps += 1;
		const loaded = loweredCount(both(warm), "loaded");
		totals.loaded += loaded;
		totals.transformed += loweredCount(both(warm), "transformed");
		const expectedLoaded = step.attrs.get("lowered-loaded");
		if (expectedLoaded != null) {
			const own: string[] = [];
			for (const line of both(warm).split("\n")) {
				if (line.startsWith(`lowered unit: loaded ${work}/`)) own.push(line.slice(`lowered unit: loaded ${work}/`.length, line.length));
			}
			own.sort();
			if (own.join(" ") != expectedLoaded) reasons.push(`${where}: loaded [${own.join(" ")}] of the project's modules, declared [${expectedLoaded}]; ${lineWith(both(warm), "lowered: loaded=")}\n${both(warm).split("\n").filter((l: string): boolean => l.startsWith(`lowered unit: transformed ${work}/`)).join("\n")}`);
		}
		const missed = step.attrs.get("lowered-missed");
		if (missed != null && !lineWith(both(warm), "lowered: loaded=").includes(missed)) reasons.push(`${where}: the build with units names no miss '${missed}': ${lineWith(both(warm), "lowered: loaded=")}`);
		const expectedReused = step.attrs.get("emitted-reused");
		if (expectedReused != null) {
			const reused: string[] = [];
			for (const line of both(warm).split("\n")) {
				if (line.startsWith(`emitted unit: reused ${work}/`)) reused.push(line.slice(`emitted unit: reused ${work}/`.length, line.length));
			}
			reused.sort();
			if (reused.join(" ") != expectedReused) reasons.push(`${where}: modules that took their stored C [${reused.join(" ")}], declared [${expectedReused}]; ${lineWith(both(warm), "emitted reuse:")}`);
		}
		const expectedTreeFree = step.attrs.get("emitted-tree-free");
		if (expectedTreeFree != null) {
			const treeFree: string[] = [];
			for (const line of both(warm).split("\n")) {
				if (line.startsWith(`emitted unit: decided without its tree ${work}/`)) treeFree.push(line.slice(`emitted unit: decided without its tree ${work}/`.length, line.length));
			}
			treeFree.sort();
			if (treeFree.join(" ") != expectedTreeFree) reasons.push(`${where}: modules whose stored C was taken with no read of their tree [${treeFree.join(" ")}], declared [${expectedTreeFree}]; ${lineWith(both(warm), "emitted reuse reads:")}`);
		}
		const expectedDecoded = step.attrs.get("analysed-decoded");
		if (expectedDecoded != null) {
			const decoded: string[] = [];
			for (const line of both(warm).split("\n")) {
				if (!line.startsWith(`analysed reuse: tree decoded ${work}/`)) continue;
				const rest = line.slice(`analysed reuse: tree decoded ${work}/`.length, line.length);
				decoded.push(rest.substring(0, rest.indexOf(" ")));
			}
			decoded.sort();
			if (lineWith(both(warm), "analysed trees of reused modules decoded:") == "") reasons.push(`${where}: the build reads no reused module's analysed unit with its tree deferred`);
			else if (decoded.join(" ") != expectedDecoded) reasons.push(`${where}: reused modules whose analysed tree was decoded [${decoded.join(" ")}], declared [${expectedDecoded}]; ${lineWith(both(warm), "analysed trees of reused modules decoded:")}`);
		}
		if (step.attrs.has("analysed-raises-stood")) {
			const unstood = both(warm).split("\n").filter((line: string): boolean => line.startsWith("analysed reuse: tree decoded ") && line.endsWith("(raisesB: no stored rows)"));
			if (unstood.length > 0) reasons.push(`${where}: reused modules, std included, had their analysed tree decoded because their stored rows did not stand them in the pass after analysis: ${unstood.join("; ")}`);
		}
		const expectedSettled = step.attrs.get("analysed-settled");
		if (expectedSettled != null) {
			const settled: string[] = [];
			for (const line of both(warm).split("\n")) {
				if (line.startsWith(`analysed reuse: settled ${work}/`)) settled.push(line.slice(`analysed reuse: settled ${work}/`.length, line.length));
			}
			settled.sort();
			if (settled.join(" ") != expectedSettled) reasons.push(`${where}: modules whose facts were settled [${settled.join(" ")}], declared [${expectedSettled}]`);
		}
		const expectedGreen = step.attrs.get("analysed-green");
		if (expectedGreen != null) {
			const green: string[] = [];
			for (const line of both(warm).split("\n")) {
				if (line.startsWith(`analysed unit: green ${work}/`)) green.push(line.slice(`analysed unit: green ${work}/`.length, line.length));
			}
			green.sort();
			if (green.join(" ") != expectedGreen) reasons.push(`${where}: modules whose reads equal those of the unit before: [${green.join(" ")}], declared [${expectedGreen}]; ${lineWith(both(warm), "analysed ceiling:")}\n${both(warm).split("\n").filter((l: string): boolean => l.startsWith(`analysed unit: red ${work}/`) || l.startsWith("analysed unit: same reads")).join("\n")}`);
		}
		if (step.attrs.has("analysed-restart") && !both(warm).includes("rebuilding without analysed reuse")) reasons.push(`${where}: no late miss after apply and no rebuild without analysed reuse:\n${both(warm)}`);
		const expectedReuse = step.attrs.get("analysed-reused");
		if (expectedReuse != null) {
			const reuse: string[] = [];
			for (const line of both(warm).split("\n")) {
				if (line.startsWith(`analysed reuse: green ${work}/`)) reuse.push(line.slice(`analysed reuse: green ${work}/`.length, line.length));
			}
			reuse.sort();
			if (reuse.join(" ") != expectedReuse) reasons.push(`${where}: modules read from their stored analysed unit: [${reuse.join(" ")}], declared [${expectedReuse}]; ${lineWith(both(warm), "analysed-reused:")}\n${both(warm).split("\n").filter((l: string): boolean => l.startsWith(`analysed reuse: red ${work}/`)).join("\n")}`);
			const readLine = lineWith(both(warm), "analysed-reuse units read: ");
			if (readLine == "") reasons.push(`${where}: the build lists modules as reused and reads no stored analysed unit`);
			else if (parseInt(readLine.slice(readLine.indexOf("units read: ") + "units read: ".length, readLine.indexOf(" of "))) < reuse.length) reasons.push(`${where}: ${reuse.length} modules of the project are listed as reused, the build says '${readLine.trim()}'`);
			else {
				const candidates = parseInt(readLine.slice(readLine.indexOf(" of ") + 4, readLine.indexOf(" candidates")));
				const trees = parseInt(readLine.slice(readLine.indexOf("tree files read: ") + "tree files read: ".length, readLine.indexOf(", row files")));
				if (!(trees <= candidates)) reasons.push(`${where}: ${trees} tree files read for ${candidates} candidates, a tree file is read once, at apply: '${readLine.trim()}'`);
			}
			if (step.attrs.has("analysed-unverified")) {
				const treesLine = lineWith(both(warm), "trees of reused modules read by: ");
				for (const consumer of env.get("MSC_UNIT_BUILD") == "1" ? ["homeTree", "bodyDigests", "wholePrograms", "hookDecls"] : ["bodyDigests"]) if (!treesLine.includes(` ${consumer} 0,`)) reasons.push(`${where}: a reused module's stage-T tree was walked by ${consumer}: '${treesLine.trim()}'`);
				if (env.get("MSC_UNIT_BUILD") == "1") {
					const decoded = both(warm).split("\n").filter((line: string): boolean => line.startsWith("analysed reuse: stage-T tree decoded "));
					for (const line of decoded) if (!line.endsWith(" (offers)")) reasons.push(`${where}: a reused module's stage-T tree was decoded by other than its offered bodies: '${line}'`);
					if (!treesLine.includes(` tDecode ${decoded.length},`)) reasons.push(`${where}: the stage-T trees decoded of reused modules are not the ${decoded.length} named by need: '${treesLine.trim()}'`);
				}
				const rowsLine = lineWith(both(warm), "analysed-reuse reach rows: extracted for ");
				if (rowsLine == "") reasons.push(`${where}: no reach rows line`);
				else {
					const extracted = parseInt(rowsLine.slice(rowsLine.indexOf("extracted for ") + "extracted for ".length, rowsLine.indexOf(" of ")));
					const modules = parseInt(rowsLine.slice(rowsLine.indexOf(" of ") + 4, rowsLine.indexOf(" modules")));
					if (!(extracted <= modules - reuse.length)) reasons.push(`${where}: reach rows extracted for ${extracted} of ${modules} modules, ${reuse.length} of them read from their stored unit, which keeps its rows: '${rowsLine.trim()}'`);
					const raiseAt = rowsLine.indexOf("raise rows collected for ");
					if (raiseAt < 0) reasons.push(`${where}: no raise rows count: '${rowsLine.trim()}'`);
					else {
						const collected = parseInt(rowsLine.slice(raiseAt + "raise rows collected for ".length, rowsLine.length));
						if (!(collected <= modules - reuse.length)) reasons.push(`${where}: raise rows collected for ${collected} of ${modules} modules, ${reuse.length} of them read from their stored unit, which keeps its rows: '${rowsLine.trim()}'`);
					}
				}
			}
			const rowsWant = step.attrs.get("alive-from-rows");
			if (rowsWant != null) {
				const fromRows: string[] = [];
				for (const line of both(warm).split("\n")) {
					if (line.startsWith(`analysed reuse: alive from rows ${work}/`)) fromRows.push(line.slice(`analysed reuse: alive from rows ${work}/`.length, line.length));
				}
				fromRows.sort();
				const aliveLine = lineWith(both(warm), "analysed-reuse alive: ");
				if (fromRows.join(" ") != rowsWant) reasons.push(`${where}: modules whose stored reach rows the alive set settled from: [${fromRows.join(" ")}], declared [${rowsWant}]; ${aliveLine.trim()}`);
				if (!aliveLine.includes(" 0 row keys with no symbol")) reasons.push(`${where}: the alive set from stored rows left row keys with no symbol, or did not settle from rows: '${aliveLine.trim()}'`);
				if (step.attrs.has("analysed-unverified") && !aliveLine.includes(" walked 0 of their trees")) reasons.push(`${where}: the alive set walked trees of modules it settled from their stored rows: '${aliveLine.trim()}'`);
			}
			const redWant = step.attrs.get("analysed-red");
			if (redWant != null) {
				const space = redWant.indexOf(" ");
				const redLine = `analysed reuse: red ${work}/${redWant.slice(0, space)} (${redWant.slice(space + 1, redWant.length)}`;
				if (!both(warm).split("\n").some((l: string): boolean => l.startsWith(redLine))) reasons.push(`${where}: no line '${redLine}'; ${both(warm).split("\n").filter((l: string): boolean => l.startsWith(`analysed reuse: red ${work}/${redWant.slice(0, space)} `)).join(" | ")}`);
			}
		}
		if (watchesAnalysis || predictsReuse) {
			const conflicts = both(warm).split("\n").filter((l: string): boolean => l.startsWith("analysed unit: same reads"));
			if (conflicts.length > 0) reasons.push(`${where}: a module whose reads equal those of the unit before analysed to another result:\n${conflicts.join("\n")}`);
		}
		const warmKeys = renderedDiagnostics(both(warm));
		const coldKeys = renderedDiagnostics(both(cold));
		if (warmKeys.join("\n") != coldKeys.join("\n")) reasons.push(`${where}: diagnostics differ from a cold build:\nwith units:\n${warmKeys.join("\n")}\ncold:\n${coldKeys.join("\n")}`);
		if (succeeded(warm) != succeeded(cold)) {
			reasons.push(`${where}: the build with units ${succeeded(warm) ? "passed" : "failed"}, the build without ${succeeded(cold) ? "passed" : "failed"}:\n${both(warm)}\n--\n${both(cold)}`);
			continue;
		}
		if (!succeeded(cold)) {
			if (!step.attrs.has("fails")) reasons.push(`${where}: the cold build failed:\n${both(cold)}`);
			continue;
		}
		const coldFiles: string[] = [];
		cFilesUnder(emitted, "", coldFiles);
		if (coldFiles.length == 0) reasons.push(`${where}: the cold build emitted no C, so nothing was compared`);
		if (warmFiles.join(",") != coldFiles.join(",")) reasons.push(`${where}: with units the build emitted [${warmFiles.join(", ")}], without [${coldFiles.join(", ")}]`);
		for (const f of coldFiles) {
			if (warmFiles.includes(f) && read(`${dir}/warm${k}/${f}`) != read(`${emitted}/${f}`)) reasons.push(`${where}: ${f} differs from a build with no unit present (diff ${dir}/warm${k}/${f} ${emitted}/${f}); ${lineWith(both(warm), "lowered: loaded=")}`);
		}
	}
	env.delete("MSC_CACHE_DIR");
	clearStepEnv(steps);
	return reasons;
}

function runLoweredCheck(caseNames: string[], everyCase: boolean): string[] {
	const reasons: string[] = [];
	const totals = new LoweredTotals();
	for (const name of caseNames) {
		const c = parseCase(`${CASES}/${name}`);
		for (const r of runLoweredCase(name, c.steps, false, totals)) reasons.push(`${name.replace(".txt", "")}: ${r}`);
		let pinned = false;
		for (const st of c.steps) if (st.attrs.has("lowered-loaded") || st.attrs.has("emitted-reused")) pinned = true;
		if (pinned) for (const r of runLoweredCase(name, c.steps, true, totals)) reasons.push(`${name.replace(".txt", "")} (danger): ${r}`);
	}
	console.log(`     ${LOWERED_CHECK}: ${caseNames.length} cases, ${totals.steps} builds, ${totals.loaded} modules loaded, ${totals.transformed} transformed`);
	if (everyCase && totals.loaded == 0) reasons.push("no build loaded a module, so the replay compared nothing a unit produced");
	return reasons;
}

const ARTIFACT_WRITERS_CHECK = "artifactWriters";

function artifactWriterEnv(work: string, cache: string, shared: boolean): void {
	env.set("MSC_CACHE_DIR", `${work}/cache`);
	env.set("MSC_GLOBAL_CACHE_DIR", cache);
	env.set("MSC_NO_GLOBAL_CACHE", shared ? "" : "1");
	env.set("MSC_SEGMENTS", shared ? "1" : "");
	env.set("MSC_NO_STD_UNIT", "");
	env.set("MSC_IC_VERIFY", "");
}

function concurrentArtifactBuilds(
	args: string[], works: string[], cache: string, reasons: string[],
): ExecFileResult[] {
	if (works.length != 2) {
		reasons.push("artifact publication check needs exactly two writers");
		return [];
	}
	const children: ChildProcess[] = [];
	const texts = ["", ""];
	const ended = [false, false];
	const problems = ["", ""];
	const results: ExecFileResult[] = [];
	try {
		for (const work of works) {
			artifactWriterEnv(work, cache, true);
			let childArgs = args;
			if (SEGMENTS_TARGET != "js" && children.length == 1) {
				childArgs = [...args, "--emit-jobs=2"];
			}
			const started = spawnChild(MSC, childArgs, {
				cwd: work, mergeStderr: true,
			});
			if (!started.ok) {
				reasons.push(`cannot start artifact writer: ${started.error.message}`);
				return results;
			}
			children.push(started.value);
		}
		const deadline = performance.now() + 60000;
		while ((!ended[0] || !ended[1]) && performance.now() < deadline) {
			for (let i = 0; i < children.length; i += 1) {
				if (ended[i]) continue;
				const got = children[i].read(ChildStream.Stdout, 10);
				if (got.ok) {
					texts[i] += got.value.data;
					ended[i] = got.value.ended;
				} else if (got.error.kind != ProcessErrorKind.Timeout) {
					problems[i] = got.error.message;
					ended[i] = true;
				}
			}
		}
		for (let i = 0; i < children.length; i += 1) {
			const status = ended[i] ? children[i].wait(30000) : children[i].kill();
			if (!ended[i]) problems[i] = "artifact writer exceeded 60000 ms";
			if (!status.ok) problems[i] += ` ${status.error.message}`;
			results.push({
				started: true,
				pipeOk: ended[i] && problems[i] == "" && status.ok,
				exitCode: status.ok ? status.value.code : -1,
				signal: status.ok ? status.value.signal : 0,
				output: texts[i], errorOutput: problems[i], startErrno: 0,
			});
		}
		return results;
	} finally {
		for (const child of children) child.close();
	}
}

function artifactWriterDifferences(
	where: string, work: string, result: ExecFileResult,
	coldWork: string, cold: ExecFileResult, reasons: string[],
): void {
	put(`${work}/build.log`, both(result));
	if (!succeeded(result) || !succeeded(cold)) {
		reasons.push(segmentFailure(where, result, cold));
		return;
	}
	if (renderedDiagnostics(both(result)).join("\n") !=
		renderedDiagnostics(both(cold)).join("\n")) {
		reasons.push(`${where}: diagnostics differ from cold`);
	}
	const warmFiles = segmentFiles(`${work}/out/debug`);
	const coldFiles = segmentFiles(`${coldWork}/out/debug`);
	if (coldFiles.length == 0 || warmFiles.join(",") != coldFiles.join(",")) {
		reasons.push(`${where}: emitted-file set differs from cold`);
	}
	for (const file of coldFiles) {
		if (read(`${work}/out/debug/${file}`) !=
			read(`${coldWork}/out/debug/${file}`)) {
			reasons.push(`${where}: ${file} differs from cold`);
		}
	}
}

function runArtifactWritersCheck(): string[] {
	const reasons: string[] = [];
	const fixture = `${ROOT}/src/test/ic/fixtures/artifactWriters`;
	const entry = `${fixture}/main.ms`;
	const dir = `${TMP}/artifactWriters-${performance.now()}`;
	if (exists(dir)) return [`artifact output root already exists: ${dir}`];
	const works = [`${dir}/writer0`, `${dir}/writer1`];
	const coldWork = `${dir}/cold`;
	const readerWork = `${dir}/reader`;
	for (const work of [...works, coldWork, readerWork]) ensureDir(work);
	const cache = `${dir}/global`;
	const args = ["build", entry, "--force", "--emit-jobs=1", "--time"];
	if (SEGMENTS_TARGET == "js") {
		args.push("--target=js");
		args.push("--output=out/debug/app.js");
	} else args.push("--emit=c");
	const variables = [...STD_UNIT_ENV, "MSC_SEGMENTS"];
	const previous = variables.map((name: string): string => env.get(name));
	try {
		artifactWriterEnv(coldWork, cache, false);
		const cold = execFileResult(MSC, args, coldWork);
		put(`${coldWork}/build.log`, both(cold));
		if (!succeeded(cold)) return [segmentFailure("cold", cold, cold)];
		const coldTwoWork = `${dir}/cold2`;
		const twoArgs = [...args, "--emit-jobs=2"];
		let coldTwo = cold;
		if (SEGMENTS_TARGET != "js") {
			ensureDir(coldTwoWork);
			artifactWriterEnv(coldTwoWork, cache, false);
			coldTwo = execFileResult(MSC, twoArgs, coldTwoWork);
			put(`${coldTwoWork}/build.log`, both(coldTwo));
			if (!succeeded(coldTwo)) {
				return [segmentFailure("cold2", coldTwo, coldTwo)];
			}
		}
		const writers = concurrentArtifactBuilds(args, works, cache, reasons);
		if (writers.length != 2) return reasons;
		for (let i = 0; i < writers.length; i += 1) {
			const two = SEGMENTS_TARGET != "js" && i == 1;
			artifactWriterDifferences(
				`writer ${i}`, works[i], writers[i],
				two ? coldTwoWork : coldWork, two ? coldTwo : cold, reasons,
			);
			if (SEGMENTS_TARGET != "js" &&
				!lineWith(both(writers[i]), "emit workers=")
					.startsWith(`emit workers=${i + 1} `)) {
				reasons.push(`writer ${i}: emitter width not observed`);
			}
		}
		if (stdUnitFiles(cache).length != 1) {
			reasons.push("writers did not share exactly one std-unit key");
		}
		for (const module of [entry, `${fixture}/flag.ms`]) {
			if (segmentsForModule(cache, module).length != 1) {
				reasons.push(`writers did not share one segment key for ${module}`);
			}
		}
		artifactWriterEnv(readerWork, cache, true);
		const reader = execFileResult(MSC, args, readerWork);
		artifactWriterDifferences("reader", readerWork, reader, coldWork, cold, reasons);
		const log = both(reader);
		if (segmentCount(log, "restored") != 2 ||
			segmentCount(log, "written") != 0 ||
			!lineWith(log, "stdUnit:").contains("state=hit")) {
			reasons.push(`reader did not validate/reuse all artifacts:\n${log}`);
		}
		if (SEGMENTS_TARGET != "js") {
			const readerTwoWork = `${dir}/reader2`;
			ensureDir(readerTwoWork);
			artifactWriterEnv(readerTwoWork, cache, true);
			const readerTwo = execFileResult(MSC, twoArgs, readerTwoWork);
			artifactWriterDifferences(
				"reader2", readerTwoWork, readerTwo,
				coldTwoWork, coldTwo, reasons,
			);
			const twoLog = both(readerTwo);
			if (segmentCount(twoLog, "restored") != 2 ||
				segmentCount(twoLog, "written") != 0 ||
				!lineWith(twoLog, "stdUnit:").contains("state=hit")) {
				reasons.push(`reader2 did not reuse all artifacts:\n${twoLog}`);
			}
			if (!lineWith(log, "emit workers=").startsWith("emit workers=1 ") ||
				!lineWith(twoLog, "emit workers=").startsWith("emit workers=2 ")) {
				reasons.push("reader emitter widths not observed");
			}
		}
		if (SEGMENTS_TARGET == "js") {
			const ran = execFileResult("node", ["out/debug/app.js"], readerWork);
			if (!succeeded(ran) || both(ran).trim() != "true") {
				reasons.push(`reader JS runtime differs: ${both(ran)}`);
			}
		}
		console.log(
			`     artifactWriters(${SEGMENTS_TARGET == "js" ? "js" : "c"}): ` +
			`two child starts before draining; evidence ${dir}`,
		);
		return reasons;
	} finally {
		for (let i = 0; i < variables.length; i += 1) {
			restoreEnv(variables[i], previous[i]);
		}
	}
}

const only = env.get("IC_ONLY") == "" ? [] as string[] : env.get("IC_ONLY").split(",");
const SLICE = (env.get("IC_SLICE") == "" ? "0/1" : env.get("IC_SLICE")).split("/");
const SLICE_INDEX = SLICE[0].parseInt() as int32;
const SLICE_COUNT = SLICE.length == 2 ? SLICE[1].parseInt() as int32 : 0;
if (SLICE_COUNT < 1 || SLICE_INDEX < 0 || SLICE_INDEX >= SLICE_COUNT) {
	console.log(`FAIL icRunner: IC_SLICE must be <index>/<count> with 0 <= index < count, got '${env.get("IC_SLICE")}'`);
	exit(2);
}
if (SLICE_COUNT > 1 && only.length > 0) {
	console.log("FAIL icRunner: IC_SLICE and IC_ONLY both choose the checks, set one");
	exit(2);
}
const allCases: string[] = [];
for (const e of readDir(CASES)) {
	if (e.endsWith(".txt")) allCases.push(e);
}
allCases.sort();
const sliceCases: string[] = [];
for (let i = 0; i < allCases.length; i++) {
	if (i % SLICE_COUNT == SLICE_INDEX) sliceCases.push(allCases[i]);
}
const names: string[] = [];
for (const e of only.length > 0 ? allCases : sliceCases) {
	if (only.length > 0 && !only.includes(e.replace(".txt", ""))) continue;
	names.push(e);
}
const SLICED_CHECKS = [STD_UNIT_CHECK, VERIFY_CLI_CHECK, SEGMENT_EVIDENCE_CHECK, ARTIFACT_WRITERS_CHECK];
function selected(check: string): boolean {
	if (only.length > 0) return only.includes(check);
	const at = SLICED_CHECKS.indexOf(check);
	return at < 0 || (allCases.length + at) % SLICE_COUNT == SLICE_INDEX;
}
const unitSelected = selected(STD_UNIT_CHECK);
const segmentsSelected = selected(SEGMENTS_CHECK);
const verifyCliSelected = selected(VERIFY_CLI_CHECK);
const segmentEvidenceSelected = selected(SEGMENT_EVIDENCE_CHECK);
const loweredSelected = selected(LOWERED_CHECK);
const artifactWritersSelected = selected(ARTIFACT_WRITERS_CHECK);
const checks = names.length + (unitSelected ? 1 : 0) +
	(segmentsSelected ? 1 : 0) + (verifyCliSelected ? 1 : 0) +
	(segmentEvidenceSelected ? 1 : 0) + (artifactWritersSelected ? 1 : 0) + (loweredSelected ? 1 : 0);
if (only.length > 0 && checks != only.length) {
	console.log(`FAIL icRunner: IC_ONLY names ${only.length} case(s), ${checks} found`);
	exit(1);
}
let failed = 0;
let expected = 0;
let skipped = 0;
removeAll(SHARED_STORE);
for (const name of names) {
	const c = parseCase(`${CASES}/${name}`);
	const result = runCase(name, c.steps, c.verify);
	clearStepEnv(c.steps);
	const reasons = result.reasons;
	const tag = name.replace(".txt", "");
	if (result.verifyReasons.length > 0) {
		failed += 1;
		for (const r of result.verifyReasons) console.log(`FAIL ${tag}: verify: ${r}`);
	} else if (c.xfail != "" && reasons.length > 0) {
		expected += 1;
		console.log(`xfail ${tag}: ${c.xfail}`);
		for (const r of reasons) console.log(`      ${r.split("\n")[0]}`);
	} else if (c.xfail != "") {
		failed += 1;
		console.log(`FAIL ${tag}: green, drop its #!XFAIL (${c.xfail})`);
	} else if (reasons.length == 0) {
		console.log(`ok   ${tag}`);
	} else {
		failed += 1;
		for (const r of reasons) console.log(`FAIL ${tag}: ${r}`);
	}
}
if (unitSelected) {
	const reasons = runStdUnitCheck();
	if (reasons.length == 0) {
		console.log(`ok   ${STD_UNIT_CHECK}`);
	} else {
		failed += 1;
		for (const r of reasons) console.log(`FAIL ${STD_UNIT_CHECK}: ${r}`);
	}
}
if (verifyCliSelected) {
	const reasons = runVerifyCliCheck();
	if (reasons.length == 0) console.log(`ok   ${VERIFY_CLI_CHECK}`);
	else {
		failed += 1;
		for (const r of reasons) console.log(`FAIL ${VERIFY_CLI_CHECK}: ${r}`);
	}
}
if (segmentEvidenceSelected) {
	const reasons = runSegmentEvidenceCheck();
	if (reasons.length == 0) console.log(`ok   ${SEGMENT_EVIDENCE_CHECK}`);
	else {
		failed += 1;
		for (const r of reasons) console.log(`FAIL ${SEGMENT_EVIDENCE_CHECK}: ${r}`);
	}
}
if (artifactWritersSelected) {
	const reasons = runArtifactWritersCheck();
	if (reasons.length == 0) console.log(`ok   ${ARTIFACT_WRITERS_CHECK}`);
	else {
		failed += 1;
		for (const r of reasons) console.log(`FAIL ${ARTIFACT_WRITERS_CHECK}: ${r}`);
	}
}
if (segmentsSelected) {
	const named = names.length > 0 && only.length > 0;
	const reasons = runSegmentsCheck(named ? names : sliceCases, !named);
	if (reasons.length == 0) {
		console.log(`ok   ${SEGMENTS_CHECK}`);
	} else {
		failed += 1;
		for (const r of reasons) console.log(`FAIL ${SEGMENTS_CHECK}: ${r}`);
	}
}
if (loweredSelected) {
	const named = names.length > 0 && only.length > 0;
	const reasons = runLoweredCheck(named ? names : sliceCases, !named);
	if (reasons.length == 0) {
		console.log(`ok   ${LOWERED_CHECK}`);
	} else {
		failed += 1;
		for (const r of reasons) console.log(`FAIL ${LOWERED_CHECK}: ${r}`);
	}
}
console.log(`ic: ${checks - failed - expected - skipped} passed, ${expected} expected red, ${skipped} skipped, ${failed} failed`);
if (failed > 0) exit(1);
