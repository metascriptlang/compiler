import { env, envPairs, execFileCapture, pid, platform } from "std/process";
import { appendFile, chmod, copyFile, ensureDir, fileSize, isDir, isExecutable, isFile, readDirNames, readFile, remove, removeAll, rename, writeFile } from "std/fs";
import { availableParallelism } from "std/os";
import { BUILDER_PREDATES, Choice, LANE_ORDER } from "./select";
import { Ended, Job, NOT_STARTED, runJobs, TIMED_OUT } from "./jobs";
import { killedForMemory, blindToTiers, builtDirectory, candidateArgs, joinedJobs, joinedTiers, fmtRoots, GRAPH_LANES_WINDOWS, compilerPath, hcrWantsIcOracle, treePeakKey, isModulePath, laneLog, LaneLog, LaneRun, maxRssMib, oneGraphArgs, partName, solanaWantsReplays, scopeTiers, TestJob, testJobs, testNode, testMode, tierCompiles, TIERS, toolsLaneNodes } from "./lanes";
import { capJobs, freeCores, idleBetween, idleOfTop, jobsInRam, lanePeaksKb, owedKb, roomKb, shareOfCores, TEST_JOB_KB, TIER_EMIT_KB } from "./host";
import { busy, green, keptFrom, logEnded, opened, resumeKey, ResumeFacts } from "./resume";
import { addLog, Finished, freshOf, judge, Judged, shortSubjects, Lane, linesOf as fileLines, mainRedsPath, notRemembered, plain, readKnown, redOnMainBefore, rerunLanes, rerunReds, rerunSubjects, rerunsWholeLane, Scope, subjectOf, summary, mainRerunFailure } from "./verdict";
import { formatKnown, heldRows, recordedKnown, unnotedRows } from "./known";
import { acquire, liveGates as liveGatesIn, release } from "./queue";

export interface Asked {
	base: string;
	release: boolean;
	record: boolean;
	local: boolean;
	offMain: string[];
	reuse: boolean;
	lanesAsked: string;
	paths: string[];
}

interface Called {
	code: number;
	text: string;
}

let stopCode: number = -1;
let queuedIn: string = "";

function call(program: string, args: string[], dir: string): Called {
	const r = execFileCapture(program, args, dir);
	return r.ok ? { code: 0, text: r.value } : { code: r.error.exitCode == 0 ? 1 : r.error.exitCode as number, text: `${r.error.output}${r.error.errorOutput}` };
}

const windows = platform == "windows";

function procReadable(path: string): boolean {
	return windows ? call("sh", ["-c", `[ -r ${path} ]`], "").code == 0 : isFile(path);
}

function say(line: string): void {
	console.log(line);
}

function die(message: string): never {
	console.error(`gate: ${message}`);
	stopCode = 2;
	throw new Error(message);
}

function fmtSecs(secs: number): string {
	const rest = secs % 60;
	return `${Math.floor(secs / 60)}m${rest < 10 ? "0" : ""}${rest}s`;
}

function seconds(sinceMs: number): number {
	return Math.floor((performance.now() - sinceMs) / 1000);
}

function linesOf(text: string): string[] {
	return text.split("\n").filter((line: string): boolean => line != "");
}

function tail(text: string, count: number): string {
	const lines = text.split("\n");
	if (lines.length > 0 && lines[lines.length - 1] == "") lines.pop();
	const kept = lines.slice(lines.length > count ? lines.length - count : 0);
	return kept.length == 0 ? "" : `${kept.join("\n")}\n`;
}

const ERRORS_SHOWN = 20;
const NODE_KILL_GRACE_SECS = 300;

export function laneJobLimitSecs(nodeLimitSecs: number): number {
	return nodeLimitSecs + NODE_KILL_GRACE_SECS;
}

export function failureTail(output: string, count: number): string {
	const lines = plain(output).split("\n");
	while (lines.length > 0 && lines[lines.length - 1] == "") lines.pop();
	const from = lines.length > count ? lines.length - count : 0;
	const kept: string[] = [];
	let errors = 0;
	for (let i = 0; i < from; i++) {
		if (!lines[i].startsWith("error")) continue;
		errors++;
		if (errors > ERRORS_SHOWN) continue;
		kept.push(lines[i]);
		if (i + 1 < from && lines[i + 1].trimStart().startsWith("-->")) kept.push(lines[i + 1]);
	}
	if (errors > ERRORS_SHOWN) kept.push(`---- ${errors - ERRORS_SHOWN} more error line(s) not shown`);
	const head = kept.length > 0 ? [`---- error lines above the last ${count} lines`] : [];
	const shown = head.concat(kept).concat(lines.slice(from));
	return shown.length == 0 ? "" : `${shown.join("\n")}\n`;
}

interface GreenLogs {
	logs: NodeLog[];
	note: string;
}

export interface NodeLog {
	name: string;
	text: string;
}

// A lane node that fails prints its whole log in the build's output, then `error: lane <name>: ...`; its capture file and the
// `lanes` directory are not made, so this is the only place the log of a red lane is.
export function failedLaneLogs(output: string): NodeLog[] {
	const found: NodeLog[] = [];
	let held: string[] = [];
	for (const line of output.split("\n")) {
		if (!line.startsWith("error: lane ")) {
			held.push(line);
			continue;
		}
		const rest = line.substring("error: lane ".length);
		const colon = rest.indexOf(": ");
		if (colon > 0) found.push({ name: rest.substring(0, colon), text: `${held.join("\n")}\n` });
		held = [];
	}
	return found;
}

// Each lane node's state word in a build's summary (`--summary=all`), in its order; a node drawn again under a second
// dependent is a back-reference, `(shown above)` or `(+N more dependencies shown above)`, which carries no state.
function laneNodeStates(output: string): string[][] {
	const found: string[][] = [];
	for (const line of output.split("\n")) {
		const at = line.indexOf("- lane ");
		if (at < 0) continue;
		const words = line.substring(at + "- lane ".length).split(" ");
		if (words.length > 1 && !words[1].startsWith("(")) found.push([words[0], words[1]]);
	}
	return found;
}

export function laneNodesIn(output: string, states: string[]): string[] {
	return laneNodeStates(output).filter((row: string[]): boolean => states.includes(row[1])).map((row: string[]): string => row[0]);
}

const TREE_PEAK_AWK = `function keyOf(cmd,   at, head, n, w, i, out) {
	at = index(cmd, " env -u FORCE_COLOR")
	if (cmd ~ /^[^ ]*bash -c / && at > 0) {
		head = substr(cmd, 1, at - 1)
		n = split(head, w, " ")
		return n >= 2 ? w[n - 1] : ""
	}
	if (index(cmd, "--tests-no-exec") > 0) {
		n = split(cmd, w, " ")
		for (i = 1; i <= n; i++) if (index(w[i], "--output=") == 1) { out = w[i]; sub(/.*_test_/, "", out); return "tests." out ".link" }
		return ""
	}
	if (index(cmd, " build ") > 0 && index(cmd, "index.ms") > 0) return "compiler"
	return ""
}
BEGIN {
	ps = "ps axww -o pid=,ppid=,rss=,command="
	seen = 0; idle = 0
	while (1) {
		delete parent; delete rss; delete cmd; engine = ""
		while ((ps | getline line) > 0) {
			n = split(line, f, " ")
			if (n < 4) continue
			p = f[1]; parent[p] = f[2]; rss[p] = f[3]
			c = line; sub(/^ *[0-9]+ +[0-9]+ +[0-9]+ +/, "", c); cmd[p] = c
			if (engine == "" && index(c, match_) > 0 && c ~ / lanes$/) engine = p
		}
		close(ps)
		if (engine == "") { if (++idle > (seen ? 2 : 7)) break; system("sleep 2"); continue }
		seen = 1; idle = 0
		delete sum
		for (p in rss) {
			q = p; child = ""
			while (q != "" && q != "0" && q != "1" && q != engine) { child = q; q = parent[q] }
			if (q == engine && child != "") sum[child] += rss[p]
		}
		for (c2 in sum) { k = keyOf(cmd[c2]); if (k != "" && sum[c2] > peak[k]) peak[k] = sum[c2] }
		system("sleep 2")
	}
	for (k in peak) print k, peak[k]
}
`;

export function laneNodesOutside(output: string, states: string[]): string[] {
	return laneNodeStates(output).filter((row: string[]): boolean => !states.includes(row[1])).map((row: string[]): string => row[0]);
}

// The reading of a failed build of `lane`: the logs of its failed nodes beside `green`, the logs of the nodes that passed,
// which a second build of those makes readable; null when they hold no red verdict of the lane
export function failedBuildLog(lane: string, output: string, green: NodeLog[]): LaneLog | null {
	const files = new Map<string, string>();
	const names: string[] = [];
	for (const f of green.concat(failedLaneLogs(output))) {
		files.set(`${f.name}.log`, f.text);
		names.push(`${f.name}.log`);
	}
	const made = laneLog(lane, names, (name: string): string | null => files.get(name) ?? null);
	return made.rc > 0 ? made : null;
}

function read(path: string): string | null {
	const text = readFile(path);
	return text.ok ? text.value : null;
}

function put(path: string, content: string): void {
	if (!writeFile(path, content).ok) die(`cannot write ${path}`);
}

function fileDigest(path: string): string {
	if (!isFile(path)) return "none";
	const made = platform == "darwin" ? call("shasum", ["-a", "256", path], "") : call("sha256sum", [path], "");
	return made.code == 0 ? made.text.split(" ")[0] : "none";
}

function treeKey(top: string, rev: string): string {
	const rows = linesOf(call("git", ["ls-tree", rev, "src/"], top).text).filter((row: string): boolean => !row.endsWith("\tsrc/test"))
		.concat(linesOf(call("git", ["ls-tree", rev, "std", "runtime"], top).text));
	if (rows.length == 0) return "";
	const held = `${top}/out/gate/tree.rows`;
	put(held, `${rows.join("\n")}\n`);
	const key = call("git", ["hash-object", held], top);
	remove(held);
	return key.code == 0 ? key.text.trim() : "";
}

function cleanUnder(top: string, paths: string[]): boolean {
	return call("git", ["status", "--porcelain", "--"].concat(paths), top).text.trim() == "";
}

function stamp(): string {
	return call("date", ["+%F %T"], "").text.trim();
}

function addRow(path: string, header: string, cells: string[]): void {
	if (!isFile(path) || fileSize(path) == 0) writeFile(path, `${header}\n`);
	appendFile(path, `${cells.join("\t")}\n`);
}

function refreshBuilder(source: string, dest: string, key: string): boolean {
	const fresh = `${dest}.new`;
	const previous = `${dest.endsWith(".exe") ? dest.substring(0, dest.length - 4) : dest}.prev`;
	const keyFile = `${dest.endsWith(".exe") ? dest.substring(0, dest.length - 4) : dest}.key`;
	if (!copyFile(source, fresh).ok) {
		remove(fresh);
		say(`gate: builder not refreshed: cannot copy ${source} to ${fresh}`);
		return false;
	}
	chmod(fresh, 0o755);
	if (isFile(dest)) {
		remove(previous);
		if (!rename(dest, previous).ok) {
			remove(fresh);
			say(`gate: builder not refreshed: cannot move ${dest} aside`);
			return false;
		}
	}
	if (!rename(fresh, dest).ok) {
		remove(fresh);
		if (isFile(previous)) rename(previous, dest);
		say(`gate: builder not refreshed: cannot move the new builder to ${dest}`);
		return false;
	}
	if (!writeFile(keyFile, `${key}\n`).ok) {
		say(`gate: builder not refreshed: cannot write ${keyFile}`);
		return false;
	}
	say(`gate: builder refreshed: ${dest} is the candidate for tree ${key.substring(0, 12)} (previous kept as ${previous.substring(previous.lastIndexOf("/") + 1)})`);
	return true;
}

function promoteBuilder(top: string, base: string): void {
	const windows = isFile(`${top}/msc.exe`);
	const greenBuilder = windows ? `${top}/msc.green.exe` : `${top}/msc.green`;
	if (!isFile(greenBuilder)) return;
	const key = (read(`${top}/msc.green.key`) ?? "").trim();
	if (key == "" || key != treeKey(top, base)) return;
	if (!refreshBuilder(greenBuilder, windows ? `${top}/msc.exe` : `${top}/msc`, key)) return;
	remove(greenBuilder);
	remove(`${top}/msc.green.key`);
	remove(`${top}/msc.green.prev`);
}

function adoptBuilder(top: string, cand: string, candKey: string, ran: string[]): void {
	if (!ran.includes("build") || candKey == "" || (read(`${cand}.key`) ?? "").trim() != candKey) return;
	if (!cleanUnder(top, ["src", "std", "runtime"]) || treeKey(top, "HEAD") != candKey) return;
	if ((read(`${top}/msc.key`) ?? "").trim() == candKey || (read(`${top}/msc.green.key`) ?? "").trim() == candKey) {
		say(`gate: builder already current for tree ${candKey.substring(0, 12)}`);
		return;
	}
	refreshBuilder(cand, isFile(`${top}/msc.exe`) ? `${top}/msc.green.exe` : `${top}/msc.green`, candKey);
}

function pathBuilder(): string {
	const found = call("sh", ["-c", windows ? 'cygpath -m "$(command -v msc)"' : "command -v msc"], "").text.trim();
	return windows && found != "" && !isFile(found) && isFile(`${found}.exe`) ? `${found}.exe` : found;
}

export function builderSkipsTests(builder: string): boolean {
	return builder != "" && call(builder, ["--help"], "").text.includes("--tests-skip-from");
}

export function rootBuilder(top: string): string {
	const own = windows ? `${top}/msc.exe` : `${top}/msc`;
	return isFile(own) && (windows || isExecutable(own)) ? own : pathBuilder();
}

function hostCores(): number {
	return Math.max(1, availableParallelism());
}

function alive(id: string): boolean {
	if (call("sh", ["-c", `kill -0 ${id} 2>/dev/null`], "").code == 0) return true;
	return windows && call("tasklist", ["/FI", `PID eq ${id}`, "/NH", "/FO", "CSV"], "").text.includes(`,"${id}",`);
}

function liveGates(home: string): number {
	const live = liveGatesIn(`${home}/.metascript/gates`, `${pid}`, alive);
	if (!live.ok) die(live.error);
	else return live.value;
}

function slowStarts(count: number): number {
	let slow: number = 0;
	for (let i = 0; i < count; i++) {
		const since = performance.now();
		call(windows ? "true" : "/usr/bin/true", [], "");
		if (performance.now() - since > 500) slow += 1;
	}
	return slow;
}

function freeNow(): string {
	if (procReadable("/proc/stat")) {
		const first = call("head", ["-1", "/proc/stat"], "").text;
		call("sleep", ["0.5"], "");
		return freeCores(idleBetween(first, call("head", ["-1", "/proc/stat"], "").text), hostCores());
	}
	return freeCores(idleOfTop(call("top", ["-l", "2", "-n", "0", "-s", "1"], "").text), hostCores());
}

export function testPeakKb(ram: string, node: string): number {
	const own = wholeNumber(read(`${ram}/peak.${node}`) ?? "");
	if (own >= 0) return own;
	let most: number = -1;
	const names = readDirNames(ram);
	for (const name of names.ok ? names.value : []) if (name.startsWith("peak.")) most = Math.max(most, wholeNumber(read(`${ram}/${name}`) ?? ""));
	return most >= 0 ? most : TEST_JOB_KB;
}

function putPeak(ram: string, name: string, kb: number): void {
	if (kb == 0 || !ensureDir(ram).ok) return;
	writeFile(`${ram}/${name}.${pid}`, `${kb}\n`);
	rename(`${ram}/${name}.${pid}`, `${ram}/${name}`);
}

export function measuresOnlyItsScope(node: string, programs: string): boolean {
	return programs != "" && ["corpus", "san", "tsan"].includes(treePeakKey(node));
}

function recordTreePeak(ram: string, node: string, kb: number): void {
	const file = `tree.${treePeakKey(node)}`;
	putPeak(ram, file, Math.max(kb, wholeNumber(read(`${ram}/${file}`) ?? "")));
}

export function treePeaksHere(ram: string): string {
	const names = readDirNames(ram);
	const pairs: string[] = [];
	for (const name of (names.ok ? names.value : []).filter((n: string): boolean => n.startsWith("tree.")).sort()) {
		const kb = wholeNumber(read(`${ram}/${name}`) ?? "");
		if (kb > 0) pairs.push(`${name.substring(5)}:${Math.ceil(kb / 1024)}`);
	}
	return pairs.join(",");
}

function recordLanePeaks(ram: string, output: string): void {
	for (const [node, kb] of lanePeaksKb(output)) putPeak(ram, `lane.${node}`, kb);
}

export interface Ticket {
	path: string;
	kb: number;
}

// a ticket is "<KB> <gate pid>" in run.*; one whose gate is gone counts for nothing and goes
export function liveTickets(ram: string): Ticket[] {
	const live: Ticket[] = [];
	const names = readDirNames(ram);
	for (const name of names.ok ? names.value : []) {
		if (!name.startsWith("run.")) continue;
		const words = (read(`${ram}/${name}`) ?? "").trim().split(" ");
		if (words.length == 2 && alive(words[1])) live.push({ path: `${ram}/${name}`, kb: wholeNumber(words[0]) });
		else remove(`${ram}/${name}`);
	}
	return live;
}

function testRssKb(): number {
	const held = call("sh", ["-c", `procs=$(grep -lsaE 'test.--time|/_test_' /proc/[0-9]*/cmdline 2>/dev/null | sed 's#/cmdline$#/status#'); [ -n "$procs" ] || { echo 0; exit; }; cat $procs 2>/dev/null | awk '/^VmRSS:/ { s += $2 } END { print s + 0 }'`], "");
	return Math.max(0, wholeNumber(held.text));
}

function emitRoomKb(): number {
	if (procReadable("/proc/meminfo")) return roomKb(call("cat", ["/proc/meminfo"], "").text, 0);
	return Math.floor(Math.max(0, wholeNumber(call("sysctl", ["-n", "hw.memsize"], "").text)) / 1024 * 0.9);
}

export function testRoomKb(ram: string): number | null {
	if (!procReadable("/proc/meminfo")) return null;
	return roomKb(call("cat", ["/proc/meminfo"], "").text, owedKb(liveTickets(ram).map((t: Ticket): number => t.kb), testRssKb()));
}

export function ticketOf(ram: string, kb: number): string {
	const path = `${ram}/run.${pid}.${performance.now()}`;
	if (ensureDir(ram).ok) writeFile(path, `${kb} ${pid}\n`);
	return path;
}

function childEnvironment(buildJobs: number): Record<string, string> {
	const variables = envPairs();
	variables.delete("NO_COLOR");
	variables.delete("FORCE_COLOR");
	variables.set("MSCORPUS_BUILD_JOBS", `${buildJobs}`);
	return variables;
}

function wholeNumber(text: string): number {
	const trimmed = text.trim();
	if (trimmed == "") return -1;
	for (let i = 0; i < trimmed.length; i++) if (trimmed.charCodeAt(i) < 48 || trimmed.charCodeAt(i) > 57) return -1;
	return trimmed.parseFloat();
}

function setting(name: string, otherwise: number): number {
	const given = wholeNumber(env.get(name));
	return given < 0 ? otherwise : given;
}

interface Part {
	job: TestJob;
	lane: string;
	node: string;
	file: string;
}

interface Running {
	lane: string;
	text: string;
	rc: number;
	secs: number;
	done: boolean;
}

export function drive(top: string, asked: Asked, choice: Choice): number {
	stopCode = -1;
	queuedIn = "";
	try {
		return driven(top, asked, choice);
	} catch (e) {
		if (stopCode < 0) throw e;
		return stopCode;
	} finally {
		if (queuedIn != "") release(queuedIn, `${pid}`);
	}
}

function driven(top: string, asked: Asked, choice: Choice): number {
	const home = windows && env.get("USERPROFILE") != "" ? env.get("USERPROFILE") : env.get("HOME");
	const out = `${top}/out/gate`;
	const cand = `${out}/msc${windows ? ".exe" : ""}`;
	const known = `${top}/src/test/known-red.json`;
	const hostKnown = env.get("GATE_KNOWN_LOCAL") != "" ? env.get("GATE_KNOWN_LOCAL") : `${home}/.metascript/known-red.local.json`;
	const lanes = choice.lanes;
	const buildLimit = env.get("MSCORPUS_BUILD_JOBS");
	const checked = capJobs(1, [env.get("GATE_PAR"), buildLimit]);
	if (!checked.ok) die(checked.error);
	if (asked.local && !asked.record) die("--local only modifies --record");
	if (asked.record && !asked.local && platform != "darwin") die("--record rewrites the tracked set, which runs on macOS on a clean main; a red only one platform or host shows is not recorded: it gets a compiler inbox card (~/metascript/.inbox/compiler/)");
	if (asked.record && asked.offMain.length > 0) die(`--record: this checkout differs from main on paths the lanes test:\n${asked.offMain.slice(0, 5).map((path: string): string => `  ${path}`).join("\n")}`);
	if (windows) for (const lane of lanes) if (!GRAPH_LANES_WINDOWS.includes(lane)) die(`lane '${lane}' has no run through the build graph on Windows (${GRAPH_LANES_WINDOWS.join(" ")})`);
	ensureDir(out);
	put(`${out}/explained`, choice.lines.slice(choice.saidWhileChoosing).map((line: string): string => `${line}\n`).join(""));
	promoteBuilder(top, asked.base);
	const builder = rootBuilder(top);
	if (builder == "") die("no ./msc and no msc on PATH");
	const candKey = cleanUnder(top, ["src", "std", "runtime"]) ? treeKey(top, "HEAD") : "";
	const compilerFlag = platform == "darwin" && env.get("MSC_NATIVE_TOOLCHAIN") == "" && call("sh", ["-c", "command -v clang"], "").code == 0 ? ["--cc=clang"] : [];

	const knownFiles = [known, hostKnown].filter((file: string): boolean => isFile(file));
	const rows = new Map<string, string[]>();
	const heldOnHost = new Map<string, string[]>();
	if (isFile(known)) {
		if (isFile(hostKnown)) readKnown(heldOnHost, hostKnown);
		const unnoted: string[] = [];
		for (const file of knownFiles) {
			const parsed = JSON.parseValue(read(file) ?? "");
			if (!parsed.ok) die(`${file} is not readable JSON`);
			else for (const row of unnotedRows(parsed.value, file)) unnoted.push(row);
			readKnown(rows, file);
		}
		if (unnoted.length > 0 && !asked.record) {
			for (const row of unnoted) console.error(row);
			die("known red(s) without a note: each one names why it is still red, or the card that owns it");
		}
	}
	const gateLedger = env.get("GATE_LEDGER") != "" ? env.get("GATE_LEDGER") : `${home}/.metascript/gate.tsv`;
	const selectLedger = env.get("GATE_SELECT_LEDGER") != "" ? env.get("GATE_SELECT_LEDGER") : `${home}/.metascript/gate-select.tsv`;
	const tree = top.substring(top.lastIndexOf("/") + 1);
	let waited: number = 0;
	const ledger = (cells: string[]): void => addRow(gateLedger, "ts\ttree\tlane\tsecs\trc\tred\tknown\tnew\tflaky\twait", [stamp(), tree].concat(cells).concat([`${waited}`]));
	const selectRow = (cells: string[]): void => addRow(selectLedger, "ts\ttree\tstep\tsecs\tkept\ttotal\tcached_corpus\tcached_san\tunkeyed", [stamp(), tree].concat(cells));
	if (!choice.narrowed && (lanes.includes("corpus") || lanes.includes("san"))) selectRow(["select-off", "0", "", "", "", "", ""]);
	removeAll(`${out}/emit`);
	remove(`${out}/stale`);
	remove(`${out}/known-red.pruned.json`);

	const started = performance.now();
	if (lanes.join(" ") != "tools") {
		if (env.get("GATE_QUEUE") != "0") {
			queuedIn = `${home}/.metascript/gates`;
			const queued = acquire(queuedIn, `${pid}`, tree, {
				alive, say,
				pause: (): void => { call("sleep", ["2"], ""); },
				seconds: (): number => Math.floor(performance.now() / 1000),
			});
			if (!queued.ok) die(queued.error);
			else waited += queued.value;
		}
		const slow = slowStarts(20);
		if (slow >= 5) say(`gate: WARNING this host is stalling on process start (${slow} of 20 took over 0.5 s); every lane will run several times slower until a reboot clears it`);
	}
	let slots: number = 1;
	const share = (): void => {
		const given = env.get("GATE_PAR");
		const made = capJobs(given == "" ? shareOfCores(hostCores(), liveGates(home), 5) : given.parseFloat(), [given]);
		if (!made.ok) die(made.error);
		else slots = made.value;
	};
	share();
	let parGiven = env.get("GATE_PAR");
	let workersGiven = buildLimit;
	const laneLimit = setting("GATE_LANE_LIMIT", 5400);
	const roomGiven = env.get("GATE_MAXRSS");
	const roomMib = roomGiven == "" ? Math.floor(emitRoomKb() / 1024) : maxRssMib(roomGiven) ?? die(`GATE_MAXRSS=${roomGiven}: expected a size with its unit, as --maxrss takes it (32Gi, 30518Mi)`);
	if (roomGiven == "") say(`gate: GATE_MAXRSS unset, so the lanes hold this host's room, ${roomMib} MiB`);

	const environment: string[] = [];
	for (const pair of envPairs()) environment.push(`${pair[0]}=${pair[1]}`);
	const facts: ResumeFacts = {
		head: call("git", ["rev-parse", "HEAD"], top).text.trim(), base: call("git", ["rev-parse", "--verify", "-q", `${asked.base}^{commit}`], top).text.trim(),
		lanes, release: asked.release, lanesAsked: asked.lanesAsked, narrowed: choice.narrowed, raiser: choice.raiser,
		builder: fileDigest(builder), known: fileDigest(known), hostKnown: fileDigest(hostKnown),
		environment,
	};
	const key = !asked.record && cleanUnder(top, []) && facts.head != "" && facts.base != "" ? resumeKey(facts) : "";
	const kept = keptFrom(read(`${out}/resume`), key, fileDigest(cand));
	remove(`${out}/resume`);
	if (key != "") put(`${out}/resume`, opened(key));
	if (kept.length > 0) say(`gate: resuming after a load timeout on the same tree and candidate, kept green: ${kept.join(" ")}`);
	const skips = (lane: string): boolean => (asked.reuse || kept.includes(lane)) && logEnded(read(`${out}/${lane}.log`));
	const note = (text: string): void => {
		if (key != "") appendFile(`${out}/resume`, text);
	};

	const ran: string[] = [];
	const blocked: string[] = [];
	let stopped = "";
	let selected = false;
	let redSum: number = 0;
	let newSum: number = 0;
	let flakySum: number = 0;
	let staleOnHost = false;
	const stale: string[] = [];
	const recorded: string[][] = [];
	const toolPaths = choice.why.filter((row: string[]): boolean => row[0] == "tools").map((row: string[]): string => row[1]);
	const solanaPaths = choice.why.filter((row: string[]): boolean => row[0] == "solana").map((row: string[]): string => row[1]);
	const hcrPaths = choice.why.filter((row: string[]): boolean => row[0] == "hcr").map((row: string[]): string => row[1]);
	const routed = choice.why.map((row: string[]): string => row[1]);

	const coresFree = (): boolean => {
		const most = env.get("GATE_WAIT_MAX") == "" ? 1800 : env.get("GATE_WAIT_MAX").parseFloat();
		const need = shareOfCores(hostCores(), liveGates(home), 5);
		const since = performance.now();
		let shown: number = -60;
		while (most >= 0) {
			const free = freeNow();
			if (free.parseFloat() >= need) break;
			if (seconds(since) >= most) {
				waited += seconds(since);
				ledger(["busy", "0", "75", "0", "0", "0", "0"]);
				note(busy(fileDigest(cand)));
				say(`gate: BUSY ${free} free cores < ${need} after ${seconds(since)}s`);
				return false;
			}
			if (seconds(since) - shown >= 60) {
				shown = seconds(since);
				say(`gate: waiting, ${free} free cores < ${need} (${shown}s/${most}s)`);
			}
			call("sleep", ["5"], "");
		}
		waited += seconds(since);
		return true;
	};
	let candidateFailure = "";
	let candidateSecs: number = 0;
	if (lanes.includes("build") && !skips("build")) {
		if (!coresFree()) return 75;
		remove(`${cand}.key`);
		remove(`${cand}_link.rsp`);
		const width = capJobs(shareOfCores(hostCores(), liveGates(home), 1), [workersGiven != "" ? workersGiven : parGiven]);
		if (!width.ok) die(width.error);
		const job: Job = { name: "candidate", program: builder, args: candidateArgs(), cwd: top, environment: childEnvironment(width.ok ? width.value : 1), limitSecs: laneJobLimitSecs(laneLimit) };
		runJobs([job], 1, (next: Job, startedAt: number[]): boolean => true, (e: Ended): void => {
			candidateSecs = e.secs;
			const dir = builtDirectory(e.output);
			if (e.code != 0 || dir == null) candidateFailure = `${failureTail(e.output, 40)}FAIL self-host: the candidate compiler did not build\n`;
			else {
				remove(cand);
				if (!copyFile(`${dir}/candidate`, cand).ok || !chmod(cand, 0o755).ok) candidateFailure = `FAIL self-host: the build graph left no candidate in ${dir}\n`;
			}
		});
		say(`gate: candidate ${fmtSecs(candidateSecs)}${candidateFailure == "" ? "" : ", did not build"}`);
		ledger(["candidate", `${candidateSecs}`, candidateFailure == "" ? "0" : "1", "0", "0", "0", "0"]);
	}

	for (const phase of [LANE_ORDER]) {
		const fromFile = wholeNumber(read(env.get("GATE_PAR_FILE")) ?? "");
		if (env.get("GATE_PAR_FILE") != "" && fromFile >= 1 && `${fromFile}` != parGiven) {
			say(`gate: ${fromFile} lanes from ${env.get("GATE_PAR_FILE")} (was ${parGiven == "" ? "unset" : parGiven})`);
			parGiven = `${fromFile}`;
			slots = fromFile;
		}
		const workers = wholeNumber(read(env.get("GATE_WORKERS_FILE")) ?? "");
		if (env.get("GATE_WORKERS_FILE") != "" && workers >= 1) workersGiven = `${workers}`;
		const todo = phase.filter((lane: string): boolean => lanes.includes(lane));
		if (todo.length == 0) continue;
		if (stopped != "") {
			for (const lane of todo) say(`gate: ${lane} skipped, ${stopped} has a new red`);
			continue;
		}
		if (todo.join(" ") != "tools" && todo.some((lane: string): boolean => !skips(lane)) && !coresFree()) return 75;
		const width = capJobs(shareOfCores(hostCores(), liveGates(home), 1), [workersGiven != "" ? workersGiven : parGiven]);
		if (!width.ok) die(width.error);
		const variables = childEnvironment(width.ok ? width.value : 1);
		const programsOnly = (): void => {
			if (selected || !choice.narrowed) return;
			say(`gate: select core only · corpus and san run the ${choice.touched.length} program(s) the change adds or edits or --programs names`);
			selected = true;
		};
		if (todo.some((lane: string): boolean => ["suite", "tests", "corpus", "san"].includes(lane)) && isExecutable(cand)) programsOnly();

		const phaseStart = performance.now();
		const jobs: Job[] = [];
		const graphNodes: string[] = [];
		const launched: string[] = [];
		const scopes = new Map<string, string[]>();
		const state = new Map<string, Running>();
		const parts: Part[] = [];
		const partText = new Map<string, string>();
		const partCode = new Map<string, number>();
		let tiersKept: string[] | null = null;
		let testsHead = "";
		let suiteSkip = "";
		const ram = env.get("GATE_TEST_RAM") != "" ? env.get("GATE_TEST_RAM") : `${home}/.metascript/gate-test-ram`;
		const laneRun = (only: string): LaneRun => ({
			subject: cand, limitSecs: laneLimit, par: slots, guardShards: setting("GATE_GUARD_SHARDS", slots), hcrShards: setting("GATE_HCR_SHARDS", slots),
			testShards: setting("GATE_TEST_SHARDS", 0), raiser: choice.raiser, only, release: asked.release, solanaReplays: solanaWantsReplays(asked.release, solanaPaths),
			hcrIcOracle: hcrWantsIcOracle(asked.release, hcrPaths), suiteSkip,
			fmtRoots: fmtRoots(choice.land, asked.paths, (path: string): boolean => isFile(`${top}/${path}`)), joined: joinedTiers(tiersKept ?? []),
		});
		let programs = "";
		const graphArgsOf = (nodes: string[]): string[] => oneGraphArgs(todo, nodes, laneRun(programs), roomMib, slots, treePeaksHere(ram));
		const lanesJob = (nodes: string[]): Job => ({ name: "lanes", program: builder, args: graphArgsOf(nodes), cwd: top, environment: variables, limitSecs: laneJobLimitSecs(laneLimit * todo.length) });
		const greenLogs = (lane: string, first: Ended): GreenLogs => {
			const green = laneNodesIn(first.output, ["success", "reused"]).filter((node: string): boolean => node == lane || node.startsWith(`${lane}.`));
			if (green.length == 0) return { logs: [], note: "" };
			let again: Ended = { name: "lanes", code: NOT_STARTED, output: "", secs: 0 };
			runJobs([lanesJob(green)], 1, (next: Job, startedAt: number[]): boolean => true, (e: Ended): void => {
				again = e;
			});
			const dir = builtDirectory(again.output);
			if (again.code != 0 || dir == null || !isDir(dir)) return { logs: [], note: `${failureTail(again.output, 20)}graph: the second build of lane ${lane}'s green nodes failed\n` };
			const logs: NodeLog[] = [];
			const names = readDirNames(dir);
			for (const name of names.ok ? names.value : []) if (name.endsWith(".log")) logs.push({ name: name.substring(0, name.length - 4), text: read(`${dir}/${name}`) ?? "" });
			const ran = laneNodesIn(again.output, ["success"]);
			return { logs, note: ran.length == 0 ? "" : `graph: the second build of the green nodes ran ${ran.join(", ")} again: stored by no earlier build\n` };
		};
		const outcome = (lane: string, e: Ended, green: GreenLogs | null): LaneLog => {
			if (e.code == TIMED_OUT) return { text: tail(e.output, 40), rc: 124 };
			if (e.code != 0) {
				const logs = green == null ? [] : green.logs;
				const red = failedBuildLog(lane, e.output, logs);
				if (red != null) return { text: `${red.text}${green == null ? "" : green.note}`, rc: red.rc };
				const unfinished = laneNodesOutside(e.output, ["success", "reused"]).filter((node: string): boolean => node == lane || node.startsWith(`${lane}.`));
				const passed = laneLog(lane, logs.map((log: NodeLog): string => `${log.name}.log`), (name: string): string | null => logs.find((log: NodeLog): boolean => `${log.name}.log` == name)?.text ?? null);
				if (unfinished.length == 0 && passed.rc == 0) return passed;
				return { text: `${failureTail(e.output, 40)}${green == null ? "" : green.note}graph: the build of lane ${lane} failed${unfinished.length > 0 ? ` (${unfinished.join(", ")} did not pass)` : ""}\n`, rc: 1 };
			}
			const dir = builtDirectory(e.output);
			if (dir == null || !isDir(dir)) return { text: `${failureTail(e.output, 40)}graph: the build of lane ${lane} named no log directory\n`, rc: 1 };
			const names = readDirNames(dir);
			const made = laneLog(lane, names.ok ? names.value : [], (name: string): string | null => read(`${dir}/${name}`));
			if (made.rc < 0) return { text: `graph: the build wrote no log of lane ${lane} in ${dir}\n`, rc: 1 };
			return made;
		};
		let scanBefore = "";
		const scans: Ended[] = [];
		const testPart = (lane: string, job: TestJob): Part => ({ job, lane, node: testNode(job.file, job.shard), file: partName(lane, job) });

		for (const lane of todo) {
			put(`${out}/${lane}.scope`, "");
			if (lane != "build" && lane != "tools" && candidateFailure != "") {
				say(`gate: ${lane} skipped, the candidate compiler did not build`);
				continue;
			}
			if (lane != "build" && lane != "tools" && !isExecutable(cand)) die(`lane '${lane}' tests the candidate compiler; include the build lane`);
			if (lane == "tsan" && blocked.includes("san")) {
				say("gate: tsan BLOCKED, the san run that writes its program list was blocked on this host");
				blocked.push("tsan");
				continue;
			}
			let only = "";
			if (lane == "corpus" || lane == "san" || lane == "tsan") {
				programsOnly();
				if (choice.narrowed) {
					only = choice.touched.join(",");
					if (only == "") {
						say(`gate: ${lane} skipped, every program has a recorded pass`);
						continue;
					}
				}
				put(`${out}/${lane}.scope`, `${only}\n`);
				scopes.set(lane, only == "" ? [] : only.split(","));
			}
			launched.push(lane);
			if (skips(lane)) continue;
			state.set(lane, { lane, text: "", rc: 0, secs: 0, done: false });
			if (lane == "build") {
				if (candidateFailure != "") {
					const held = state.get(lane)!;
					held.text = candidateFailure;
					held.rc = 1;
					held.secs = candidateSecs;
					held.done = true;
				} else {
					graphNodes.push("build");
					if (choice.rcScan) {
						scanBefore = fileDigest(cand);
						jobs.push({ name: "scan", program: cand, args: ["run"].concat(compilerFlag).concat(["src/test/emitRcScan.ms", cand]).concat(compilerFlag), cwd: top, environment: variables, limitSecs: laneLimit });
					}
				}
			} else if (lane == "tools") {
				const nodes = toolsLaneNodes(asked.release || asked.record, asked.lanesAsked, toolPaths, (path: string): boolean => isFile(`${top}/${path}`));
				for (const node of nodes) graphNodes.push(node);
			} else if (lane == "suite") {
				remove(`${out}/suite.skip`);
				if (choice.suiteSkips.length > 0 && !builderSkipsTests(builder)) say(`gate: suite runs whole <- ${BUILDER_PREDATES}`);
				else if (choice.suiteSkips.length > 0) {
					suiteSkip = `${out}/suite.skip`;
					put(suiteSkip, choice.suiteSkips.map((entry: string): string => `${entry}\n`).join(""));
				}
				parts.push(testPart(lane, { file: "src/index.ms", shard: "-" }));
			} else if (lane == "tests") {
				if (asked.lanesAsked == "" && !asked.release && !asked.record) {
					if (routed.some(blindToTiers)) {
						testsHead = "tier-select: blind paths in the diff, whole\n";
						selectRow(["tier-select", "0", `${TIERS.length}`, `${TIERS.length}`, "", "", ""]);
					} else if (routed.some(compilerPath)) {
						testsHead = "tier-select: the compiler changed, whole\n";
						selectRow(["tier-select", "0", `${TIERS.length}`, `${TIERS.length}`, "", "", ""]);
					} else if (!routed.some(isModulePath)) {
						testsHead = `tier-select: 0/${TIERS.length} tiers, no changed path is a module\n`;
						selectRow(["tier-select", "0", "0", `${TIERS.length}`, "", "", ""]);
						tiersKept = [];
					} else {
						const since = performance.now();
						removeAll(`${out}/tier`);
						const emits: Job[] = [];
						for (let n = 1; n <= TIERS.length; n++) {
							ensureDir(`${out}/tier/${n}`);
							emits.push({ name: `${n}`, program: cand, args: ["build", `${top}/${TIERS[n - 1]}`, "--emit=c", "--gendeps"], cwd: `${out}/tier/${n}`, environment: variables, limitSecs: laneLimit });
						}
						runJobs(emits, jobsInRam(emitRoomKb(), TIER_EMIT_KB), (next: Job, startedAt: number[]): boolean => true, (e: Ended): void => { writeFile(`${out}/tier/${e.name}/log`, e.output); });
						const keep: string[] = [];
						for (let n = 1; n <= TIERS.length; n++) {
							const modes = readDirNames(`${out}/tier/${n}/out`);
							let deps = "";
							for (const mode of modes.ok ? modes.value.sort() : []) {
								const files = readDirNames(`${out}/tier/${n}/out/${mode}`);
								for (const file of files.ok ? files.value.sort() : []) if (deps == "" && file.endsWith(".deps")) deps = read(`${out}/tier/${n}/out/${mode}/${file}`) ?? "";
							}
							if (tierCompiles(deps, top, routed)) keep.push(TIERS[n - 1]);
						}
						put(`${out}/tier/keep`, keep.map((tier: string): string => `${tier}\n`).join(""));
						testsHead = `tier-select: ${keep.length}/${TIERS.length} tiers compile a changed path, ${fmtSecs(seconds(since))}\n`;
						ledger(["tier-select", `${seconds(since)}`, "0", "0", "0", "0", "0"]);
						selectRow(["tier-select", `${seconds(since)}`, `${keep.length}`, `${TIERS.length}`, "", "", ""]);
						tiersKept = keep;
					}
				}
				const scoped = scopeTiers(tiersKept, choice.wholeTiers.map((row: string[]): string => row[0]));
				ensureDir(`${out}/tier`);
				put(`${out}/tier/keep`, scoped.map((tier: string): string => `${tier}\n`).join(""));
				tiersKept = scoped;
				const tiers = joinedJobs(testJobs(setting("GATE_TEST_SHARDS", 0)).filter((job: TestJob): boolean => scoped.includes(job.file)));
				for (const job of tiers) parts.push(testPart(lane, job));
			} else {
				if (only != "") programs = only;
				graphNodes.push(lane);
			}
		}
		for (const part of parts) graphNodes.push(part.node);
		if (graphNodes.length > 0) jobs.push(lanesJob(graphNodes));
		if (graphNodes.length > 0 && !windows) jobs.push({ name: "treepeak", program: "awk", args: ["-v", `match_=-Dsubject=${cand} `, TREE_PEAK_AWK], cwd: top, environment: null, limitSecs: laneJobLimitSecs(laneLimit * todo.length) });
		let rerun: Part[] | null = null;
		const ended = (e: Ended): void => {
			if (e.name == "scan") {
				scans.push(e);
				return;
			}
			if (e.name == "treepeak") {
				for (const line of e.output.split("\n")) {
					const words = line.trim().split(" ");
					if (words.length == 2 && wholeNumber(words[1]) > 0 && !measuresOnlyItsScope(words[0], programs)) recordTreePeak(ram, words[0], wholeNumber(words[1]));
				}
				return;
			}
			recordLanePeaks(ram, e.output);
			if (windows) for (const [node, kb] of lanePeaksKb(e.output)) if (!measuresOnlyItsScope(node, programs)) recordTreePeak(ram, node, kb);
			const greens = new Map<string, GreenLogs>();
			const greenOf = (lane: string): GreenLogs | null => {
				if (e.code == 0 || e.code == TIMED_OUT) return null;
				if (!greens.has(lane)) greens.set(lane, greenLogs(lane, e));
				return greens.get(lane)!;
			};
			for (const part of rerun ?? parts) {
				const made = outcome(part.node, e, greenOf(part.lane == "suite" ? "suite" : "tests"));
				const shardWord = part.job.shard == "-" ? "" : ` --tests-shard=${part.job.shard}`;
				partText.set(part.file, `gate: test job=${part.file}${part.lane == "tests" ? ` --tests-in-dir${shardWord}` : suiteSkip != "" ? ` --tests-skip-from=${suiteSkip}` : " "} node=${part.node}\n${made.text}${made.rc == 137 || made.rc == 143 ? `(exit ${made.rc})\n` : ""}`);
				partCode.set(part.file, made.rc);
				const held = state.get(part.lane);
				if (held != null) held.secs = seconds(phaseStart);
			}
			if (rerun != null) return;
			for (const held of state.values()) {
				if (held.done || held.lane == "suite" || held.lane == "tests") continue;
				const made = outcome(held.lane, e, greenOf(held.lane));
				held.text = made.text;
				held.rc = made.rc;
				held.secs = seconds(phaseStart);
				held.done = true;
			}
		};
		runJobs(jobs, jobs.length, (next: Job, startedAt: number[]): boolean => true, ended);
		const killed = parts.filter((part: Part): boolean => killedForMemory(partCode.get(part.file) ?? 1, partText.get(part.file) ?? ""));
		if (killed.length > 0) {
			for (const part of killed) {
				const held = state.get(part.lane);
				if (held != null) held.text += `gate: ${part.file} was killed under host memory pressure; running it again\n`;
			}
			rerun = killed;
			runJobs([lanesJob(killed.map((part: Part): string => part.node))], 1, (next: Job, startedAt: number[]): boolean => true, ended);
		}
		const buildState = state.get("build");
		for (const scanned of scans) {
			if (buildState == null) break;
			buildState.text += scanned.output;
			if (scanned.code != 0) buildState.rc = scanned.code;
			else if (fileDigest(cand) != scanBefore) {
				buildState.text += "FAIL self-host: candidate changed during the emit rc scan\n";
				buildState.rc = 1;
			}
			buildState.secs = Math.max(buildState.secs, scanned.secs);
		}
		if (buildState != null && buildState.rc == 0 && candidateFailure == "" && candKey != "" && cleanUnder(top, ["src", "std", "runtime"]) && treeKey(top, "HEAD") == candKey) put(`${cand}.key`, `${candKey}\n`);
		for (const lane of ["suite", "tests"]) {
			const held = state.get(lane);
			if (held == null) continue;
			held.text += lane == "tests" ? testsHead : "";
			const unresolved: string[] = [];
			for (const part of parts.filter((p: Part): boolean => p.lane == lane)) {
				const text = partText.get(part.file) ?? "";
				held.text += text;
				if ((partCode.get(part.file) ?? 1) != 0) held.rc = 1;
				const counted = plain(text).split("\n").some((line: string): boolean => {
					const words = line.trim().split(" ").filter((word: string): boolean => word != "");
					return words.length > 2 && words[0] == "Test" && words[1] == "Files" && words[2].charCodeAt(0) >= 48 && words[2].charCodeAt(0) <= 57;
				});
				if (counted) continue;
				if (!unresolved.includes(part.job.file)) {
					held.text += `NORESULT ${part.job.file} > no result\n`;
					unresolved.push(part.job.file);
				}
				const causes = plain(text).split("\n").filter((line: string): boolean =>
					line.startsWith("error") || line.startsWith("Error") || line.startsWith("internal") || line.startsWith("fatal") || line.includes(": error: "));
				for (const cause of causes.slice(0, 3)) held.text += `${cause}\n`;
				held.rc = 1;
			}
			held.done = true;
		}
		for (const held of state.values()) {
			if (held.lane == "corpus" || held.lane == "san" || held.lane == "tsan") {
				const failed: string[] = [];
				for (const line of held.text.split("\n")) {
					const at = line.indexOf(" build failed — out/");
					if (at >= 0 && !line.substring(at + 16).includes(" ") && failed.length < 5) failed.push(line.substring(at + 16));
				}
				for (const file of failed) {
					const log = read(`${top}/${file}`);
					if (log != null) held.text += `---- ${file} (last 40 lines)\n${linesOf(tail(log, 40)).map((line: string): string => `    | ${line}\n`).join("")}`;
				}
			}
			put(`${out}/${held.lane}.log`, `${held.text}\nSECS=${held.secs}\nRC=${held.rc}\nEND\n`);
		}

		const read1: Lane[] = [];
		const judgedOf = new Map<string, Judged>();
		const scopeOf = (lane: string): Scope => ({ only: scopes.get(lane) ?? [], tiers: tiersKept, raiser: choice.raiser });
		const texts = new Map<string, string>();
		for (const lane of launched) {
			const text = read(`${out}/${lane}.log`) ?? "";
			texts.set(lane, text);
			addLog(read1, `${lane}.log`, text, `${top}/`);
		}
		const wanting: string[] = [];
		const triaging = env.get("GATE_TRIAGE") != "0" && !asked.release && !asked.record;
		const forked = triaging ? call("git", ["merge-base", asked.base, "HEAD"], top) : { code: 1, text: "" };
		const fork = forked.text.trim();
		const forkTree = forked.code == 0 ? call("git", ["rev-parse", `${fork}^{tree}`], top) : { code: 1, text: "" };
		const mainRedsDir = env.get("GATE_MAIN_DIR") != "" ? env.get("GATE_MAIN_DIR") : `${home}/.metascript/gate-main`;
		const memoryOf = (lane: string): string => forkTree.code == 0 ? mainRedsPath(mainRedsDir, forkTree.text.trim(), lane) : "";
		const rememberedOf = (lane: string): string[] => memoryOf(lane) == "" ? [] : fileLines(memoryOf(lane)) ?? [];
		const subjectsOf = (lane: Lane): string[] => rerunSubjects(lane.name, notRemembered(lane.name, freshOf(lane, rows, scopeOf(lane.name)), asked.paths, rememberedOf(lane.name)), asked.paths);
		if (triaging) {
			for (const lane of read1) {
				const subjects = subjectsOf(lane);
				if (subjects.length > 0) wanting.push(`${lane.name}=${rerunsWholeLane(lane.name) ? lane.name : subjects.join(",")}`);
			}
		}
		let unjudged = "";
		if (wanting.length > 0) {
			const limit = Math.floor(setting("GATE_TRIAGE_LIMIT", 1200) / 3);
			removeAll(`${top}/out/reruns`);
			const again = call(builder, ["build", "--colors=off", `-Drerun=${wanting.join(";")}`, `-DrerunBase=${fork}`, `-DlaneLimit=${limit}`, `-Dsubject=${cand}`, `-DtestMode=${testMode(asked.release)}`, "reruns"], top);
			unjudged = again.code == 0 ? mainRerunFailure(top) : `the build of the reruns failed: ${tail(again.text, 3).trim()}`;
		}
		for (const lane of read1) {
			const text = texts.get(lane.name) ?? "";
			const lines = text.split("\n");
			const secs = lane.secs;
			const rcLine = lines.filter((line: string): boolean => line.startsWith("RC=")).pop() ?? "RC=1";
			const rc = wholeNumber(rcLine.substring(3)) < 0 ? 1 : wholeNumber(rcLine.substring(3));
			if (lane.name == "san" && rc == 77 && lines.some((line: string): boolean => line.includes("!! SAN BLOCKED"))) {
				const why = lines.find((line: string): boolean => line.includes("!! SAN BLOCKED — ")) ?? "";
				say(`gate: san ${fmtSecs(secs)} · BLOCKED on this host, ${why.substring(why.indexOf("!! SAN BLOCKED — ") + 17)}`);
				blocked.push("san");
				ledger(["san", `${secs}`, `${rc}`, "0", "0", "0", "0"]);
				continue;
			}
			let onMain: string[] | null = null;
			let onSlice: string[] | null = null;
			let finished: Finished | null = null;
			let timedOut: string[] = [];
			const remembered = triaging ? rememberedOf(lane.name) : [];
			const subjects = wanting.length > 0 && unjudged == "" ? subjectsOf(lane) : [];
			let cannot = unjudged;
			if (subjects.length > 0) {
				const main = rerunReds(lane.name, `${top}/out/gate-main`, subjects);
				const slice = rerunReds(lane.name, top, subjects);
				if (!main.ok) cannot = main.error;
				else if (!slice.ok) cannot = slice.error;
				else {
					onMain = main.value.names;
					onSlice = slice.value.names;
					finished = { main: main.value.finished, slice: slice.value.finished };
					timedOut = slice.value.timedOut.concat(main.value.timedOut);
					if (memoryOf(lane.name) != "") {
						ensureDir(mainRedsDir);
						appendFile(memoryOf(lane.name), onMain.filter((red: string, at: number): boolean => onMain!.indexOf(red) == at).sort().map((red: string): string => `${red}\n`).join(""));
					}
				}
			}
			const judged = judge(lane, rows, asked.paths, onMain, onSlice, scopeOf(lane.name), remembered, finished);
			for (const late of timedOut) say(`  triage: ${late}`);
			const short = shortSubjects(lane.name, judged.owed, finished, asked.paths);
			const fromMemory = judged.others.filter((other: string): boolean => other.endsWith(`(${redOnMainBefore})`)).length;
			if (fromMemory > 0) say(`  triage: ${fromMemory} red(s) an earlier gate saw on this main stay off this slice without a rerun (${memoryOf(lane.name)})`);
			if (short.length > 0) say(`  triage: ${short.join(" ")} finished fewer than two reruns on a side, so ${judged.owed.filter((red: string): boolean => short.includes(subjectOf(lane.name, red))).length} red(s) of it stay the slice's`);
			judgedOf.set(lane.name, judged);
			const only = scopes.get(lane.name) ?? [];
			const reused = `${asked.reuse ? "(reused log) " : kept.includes(lane.name) ? "(kept from the BUSY run) " : ""}${only.length > 0 ? `on ${only.length} program(s) ` : ""}`;
			say(summary(lane, judged, `${reused}${fmtSecs(secs)}`));
			const others = judged.others.length;
			const flaky = judged.flakes.length + others;
			redSum += judged.reds.length;
			newSum += judged.owed.length;
			flakySum += flaky;
			ledger([lane.name, `${secs}`, `${rc}`, `${judged.reds.length}`, `${judged.reds.length - judged.owed.length - others}`, `${judged.owed.length}`, `${flaky}`]);
			if (cannot != "" && freshOf(lane, rows, scopeOf(lane.name)).length > 0 && rerunLanes.includes(lane.name)) say(`  triage: a rerun could not judge (${cannot}), so the new reds stay the slice's`);
			for (const other of judged.others) say(`  not the slice's: ${other.endsWith(")") ? `${other.substring(0, other.length - 1)}; ${top}/out/reruns)` : other}`);
			ran.push(lane.name);
			recorded.push([lane.name].concat(judged.reds));
			if (judged.owed.length == 0) note(green(lane.name));
			if (asked.record) continue;
			for (const row of judged.fixed) {
				const onHost = (heldOnHost.get(lane.name) ?? []).includes(row);
				say(`  known-now-green: ${row} (${onHost ? hostKnown : "src/test/known-red.json"})`);
				if (onHost) staleOnHost = true;
				stale.push(`${lane.name}\t${row}`);
			}
			if (judged.owed.length > 0) {
				stopped = lane.name;
				for (const red of judged.owed) {
					say(`  new: ${red}`);
					const at = lines.findIndex((line: string): boolean => line.includes(red));
					if (at >= 0) for (const line of lines.slice(at + 1, at + 4)) say(`       ${line}`);
				}
				say(`  log: ${out}/${lane.name}.log`);
			}
		}
	}

	remove(`${out}/resume`);
	if (asked.record) {
		const sha = call("git", ["rev-parse", "--short", "HEAD"], top).text.trim();
		const target = asked.local ? hostKnown : known;
		if (asked.local && !ensureDir(hostKnown.substring(0, hostKnown.lastIndexOf("/"))).ok) die(`--record --local: cannot create the directory of ${hostKnown}`);
		put(`${target}.prev`, isFile(target) ? read(target) ?? "" : "{}\n");
		const shared = new Map<string, string[]>();
		if (asked.local && isFile(known)) readKnown(shared, known);
		const lacking = recorded.map((reds: string[]): string[] => reds.filter((name: string, i: number): boolean => i == 0 || !(shared.get(reds[0]) ?? []).includes(name)));
		const before = JSON.parseValue(read(`${target}.prev`) ?? "");
		if (!before.ok) die(`--record: cannot read ${target}.prev`);
		else {
			const text = recordedKnown(before.value, lacking, sha);
			if (!text.ok) die(`--record: writing ${target} failed`);
			else put(target, text.value);
		}
		for (const line of linesOf(call("diff", ["-u", `${target}.prev`, target], "").text).slice(2)) say(line);
		remove(`${target}.prev`);
		const total = seconds(started);
		const rowsNow = linesOf(read(target) ?? "").filter((line: string): boolean => line.startsWith("    ")).length;
		say(`gate: RECORDED ${rowsNow} known red(s) at ${sha} (${fmtSecs(total)}) -> ${target.startsWith(`${top}/`) ? target.substring(top.length + 1) : target}`);
		ledger(["total", `${total}`, "0", `${redSum}`, `${redSum - newSum}`, `${newSum}`, `${flakySum}`]);
		return 0;
	}
	const verdict = stopped == "" ? "GREEN" : "RED";
	if (stale.length > 0) put(`${out}/stale`, stale.map((row: string): string => `${row}\n`).join(""));
	if (stale.length > 0 && verdict == "GREEN") {
		say(`gate: ${stale.length} known red(s) pass now; each one masks a regression until it is dropped`);
		const parsed = JSON.parseValue(read(known) ?? "{}");
		if (!parsed.ok) die(`writing ${out}/known-red.pruned.json failed`);
		const dropped = heldRows(parsed.value, stale);
		const text = formatKnown(parsed.value, dropped);
		if (!text.ok) die(`writing ${out}/known-red.pruned.json failed`);
		if (dropped.length > 0 && text.ok) {
			put(`${out}/known-red.pruned.json`, text.value);
			say(`  src/test/known-red.json without them: out/gate/known-red.pruned.json; tools/wt.sh land commits it as "test: drop known-red entries that are green"`);
		}
		if (staleOnHost) say(`  ${hostKnown}: a gate host replaces this file every gate; a red only one platform or host shows gets a compiler inbox card (~/metascript/.inbox/compiler/), and --record runs on macOS on a clean main`);
	}
	const total = seconds(started);
	say(`gate: ${verdict} (${ran.join(", ")}) ${fmtSecs(total)}${blocked.length > 0 ? ` · not run on this host: ${blocked.join(" ")}` : ""}`);
	ledger(["total", `${total}`, verdict == "GREEN" ? "0" : "1", `${redSum}`, `${redSum - newSum}`, `${newSum}`, `${flakySum}`]);
	if (verdict == "GREEN") adoptBuilder(top, cand, candKey, ran);
	return verdict == "GREEN" ? 0 : 1;
}

test "a corpus lane narrowed to some programs leaves the host's peak of its whole run alone" {
	assert measuresOnlyItsScope("corpus", "a,b") && measuresOnlyItsScope("san", "a") && measuresOnlyItsScope("tsan", "a");
	assert !measuresOnlyItsScope("corpus", "") && !measuresOnlyItsScope("suite", "a,b") && !measuresOnlyItsScope("tests.c3", "a");
}
