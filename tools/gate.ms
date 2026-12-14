import { argv, cwd, execFileCapture, exit } from "std/process";
import { isDir, isFile, readDirNames, readFile, removeAll, writeFile } from "std/fs";
import { Ask, choose, routeOf } from "./gate/select";
import { formatKnown, heldRows, unapprovedRows } from "./gate/known";
import { JsonKind, JsonValue } from "std/serialize/json/types";
import { builderSkipsTests, drive, rootBuilder } from "./gate/drive";
import { driveOwn } from "./gate/own";
import { caughtBy, listText, RECENT_GATES, regenerated, slowEntries, SLOW_RUNS, SuiteRun, suiteRunOf, SUITE_SLOW } from "./gate/suiteSlow";
import { Finished, freshOf, judge, Lane, linesOf, notRemembered, readKnown, readLanes, rerunLanes, rerunReds, rerunSubjects, rerunsWholeLane, shortSubjects, summary, mainRerunFailure } from "./gate/verdict";

function git(args: string[]): string[] {
	const ran = execFileCapture("git", args, cwd());
	if (!ran.ok) throw new Error(`gate: git ${args.join(" ")}: ${ran.error.errorOutput.trim()}`);
	return ran.value.split("\n").filter((line: string): boolean => line != "");
}

function jsonOf(path: string): JsonValue | null {
	const text = readFile(path);
	const parsed = text.ok ? JSON.parseValue(text.value) : null;
	return parsed != null && parsed.ok ? parsed.value : null;
}

function addedWithoutApproval(base: string, knownPath: string): Result<string[], string> {
	const fork = execFileCapture("git", ["merge-base", base, "HEAD"], cwd());
	if (!fork.ok) return Result.err("no merge base");
	const was = execFileCapture("git", ["show", `${fork.value.trim()}:src/test/known-red.json`], cwd());
	const before = JSON.parseValue(was.ok ? was.value : "{}");
	const now = jsonOf(knownPath);
	if (!before.ok || now == null) return Result.err("not JSON");
	return unapprovedRows(before.value, now);
}

function knownMode(args: string[]): number {
	const format = args.length == 2 && args[0] == "format";
	const prune = args.length == 4 && args[0] == "prune";
	if (!format && !prune) {
		console.error("usage: gate known format <known-red.json> | gate known prune <known-red.json> <file of lane<TAB>name rows> <file to write>");
		return 2;
	}
	const known = jsonOf(args[1]);
	if (known == null) {
		console.error(`gate: ${args[1]} is not readable JSON`);
		return 2;
	}
	const dropped = prune ? heldRows(known, linesOf(args[2]) ?? []) : [];
	const text = formatKnown(known, dropped);
	if (!text.ok) {
		console.error(`gate: ${args[1]}: ${text.error}`);
		return 2;
	}
	if (format) console.log(text.value.trimEnd());
	else if (dropped.length > 0 && !writeFile(args[3], text.value).ok) {
		console.error(`gate: cannot write ${args[3]}`);
		return 2;
	}
	return 0;
}

function changedSince(base: string): string[] {
	const sinceBase = execFileCapture("git", ["diff", "--name-only", "--no-renames", `${base}...HEAD`], cwd());
	const paths = (sinceBase.ok ? sinceBase.value.split("\n") : []).concat(git(["diff", "--name-only", "--no-renames", "HEAD"])).concat(git(["ls-files", "--others", "--exclude-standard"]));
	const listed: string[] = [];
	for (const path of paths.sort()) if (path != "" && !listed.includes(path)) listed.push(path);
	return listed;
}

function corpusPrograms(dir: string): string[] {
	const names: string[] = [];
	const listed = readDirNames(dir);
	if (!listed.ok) return names;
	const entries = listed.value;
	const hidden = entries.filter((entry: string): boolean => entry.startsWith(".")).sort();
	for (const entry of entries.filter((e: string): boolean => !e.startsWith(".")).sort().concat(hidden)) {
		if (isDir(`${dir}/${entry}`)) {
			if (isFile(`${dir}/${entry}/main.ms`)) names.push(entry);
		} else if (entry.endsWith(".ms")) names.push(entry.substring(0, entry.length - 3));
	}
	return names;
}

function slowMode(args: string[]): number {
	if (args.length != 2) {
		console.error(`usage: gate slow <directory of the gate hosts' logs> <${SUITE_SLOW}>`);
		return 2;
	}
	const gates = readDirNames(args[0]);
	const current = readFile(args[1]);
	if (!gates.ok || !current.ok) {
		console.error(`gate: cannot read ${gates.ok ? args[1] : args[0]}`);
		return 2;
	}
	const byHost = new Map<string, string[]>();
	const caught: string[] = [];
	let newest = "";
	const named = gates.value.filter((gate: string): boolean => gate.startsWith("q") && gate.includes("-")).sort();
	const recent = named.slice(-RECENT_GATES).map((gate: string): string => gate.substring(gate.indexOf("-") + 1));
	for (const gate of named) {
		const cut = gate.indexOf("-");
		const log = readFile(`${args[0]}/${gate}/gate-${gate}.log`);
		if (log.ok) {
			for (const red of caughtBy(log.value)) if (!caught.includes(red)) caught.push(red);
			const started = log.value.startsWith("START ") ? log.value.substring(6, 16) : "";
			if (started > newest) newest = started;
		}
		if (!isFile(`${args[0]}/${gate}/suite.log`)) continue;
		const host = gate.substring(cut + 1);
		const held = byHost.get(host);
		if (held == null) byHost.set(host, [gate]);
		else held.push(gate);
	}
	const hosts: SuiteRun[][] = [];
	for (const host of byHost.keys()) {
		if (!recent.includes(host)) continue;
		const runs: SuiteRun[] = [];
		for (const gate of byHost.get(host)!.slice(-SLOW_RUNS)) {
			const log = readFile(`${args[0]}/${gate}/suite.log`);
			const run = log.ok ? suiteRunOf(log.value) : null;
			if (run != null) runs.push(run);
		}
		if (runs.length > 0) hosts.push(runs);
	}
	if (hosts.length == 0) {
		console.error(`gate: ${args[0]} holds no suite run of a host that still gates`);
		return 2;
	}
	const made = regenerated(slowEntries(current.value), hosts, caught);
	if (!writeFile(args[1], listText(made.entries, newest)).ok) {
		console.error(`gate: cannot write ${args[1]}`);
		return 2;
	}
	console.log(`gate: ${args[1]}: ${made.entries.length} slow tests from ${hosts.length} host(s) (${made.measured} measured slow, ${made.carried} kept unmeasured, ${made.caught} left out for naming a slice's red)`);
	return 0;
}

function wordsOfGateSh(words: string[]): string[] {
	const made: string[] = [];
	for (let i = 0; i < words.length; i++) {
		if (["--base", "--lanes", "--with", "--programs"].includes(words[i]) && i + 1 < words.length) {
			made.push(`${words[i]}=${words[i + 1]}`);
			i += 1;
		} else made.push(words[i]);
	}
	return made;
}
const driving = argv.length > 1 && argv[1] == "run";
const given = driving ? ["run"].concat(wordsOfGateSh(argv.slice(2))) : argv.slice(1);
const params = given.filter((a: string): boolean => !a.startsWith("--"));
const flags = given.filter((a: string): boolean => a.startsWith("--"));
function flag(name: string): string | null {
	const given = flags.find((f: string): boolean => f.startsWith(`--${name}=`));
	return given == null ? null : given.substring(name.length + 3);
}
function listFlag(name: string): string[] {
	return (flag(name) ?? "").split(",").filter((item: string): boolean => item != "");
}
if (params.length > 0 && params[0] == "route") {
	const listed = params.length == 2 ? linesOf(params[1]) : null;
	if (listed == null) {
		console.error("usage: gate route <file of paths, one per line>");
		exit(2);
	}
	for (const path of listed ?? []) for (const lane of routeOf(path)) console.log(`${lane}\t${path}`);
	exit(0);
}
if (driving) {
	const known = ["--full", "--release", "--record", "--local", "--reuse", "--dry-run"];
	const strange = flags.filter((f: string): boolean => !known.includes(f) && !["base", "lanes", "with", "programs"].some((name: string): boolean => f.startsWith(`--${name}=`)));
	if (params.length > 1 || strange.length > 0) {
		console.error(`usage: gate run [--base <rev>] [--lanes a,b | --full | --release | --record [--local] | --with a,b] [--programs x,y] [--reuse] [--dry-run]; tools/gate.sh runs the rest (${strange.concat(params.slice(1)).join(" ")})`);
		exit(2);
	}
}
if (params.length > 0 && (params[0] == "lanes" || driving)) {
	const asked: Ask = { release: flags.includes("--release"), record: flags.includes("--record"), full: flags.includes("--full"), lanes: listFlag("lanes"), added: listFlag("with"), programs: listFlag("programs") };
	const top = git(["rev-parse", "--show-toplevel"])[0];
	const listed = flag("paths");
	const paths = listed == null ? changedSince(flag("base") ?? "main") : linesOf(listed) ?? [];
	const slow = readFile(`${top}/${SUITE_SLOW}`);
	const told = flag("builder-skips");
	const builderSkips = told != null ? told == "1" : builderSkipsTests(rootBuilder(top));
	const made = choose(paths, asked, corpusPrograms(`${top}/src/test/corpus/programs`), slow.ok ? slowEntries(slow.value) : [], builderSkips);
	if (!made.ok) {
		console.error(`gate: ${made.error}`);
		exit(2);
	}
	const said = made.ok ? made.value.lines : [];
	const early = made.ok ? made.value.saidWhileChoosing : 0;
	for (const line of said.slice(0, early)) console.log(line);
	const knownPath = `${top}/src/test/known-red.json`;
	if (!flags.includes("--record") && isFile(knownPath)) {
		const base = flag("base") ?? "main";
		const added = addedWithoutApproval(base, knownPath);
		if (!added.ok) {
			console.error(`gate: cannot compare src/test/known-red.json with its copy at the merge base with ${base}`);
			exit(2);
		}
		if (added.ok && added.value.length > 0) {
			for (const row of added.value) console.log(row);
			console.log(`gate: RED (known red(s) added without the person's yes: record it in "approved" as the date and their words)`);
			exit(1);
		}
	}
	for (const line of said.slice(early)) console.log(line);
	if (!driving || flags.includes("--dry-run") || !made.ok || made.value.lanes.length == 0) exit(0);
	else {
		const offMain: string[] = [];
		if (asked.record) for (const path of changedSince("main")) if (routeOf(path).some((lane: string): boolean => lane != "tools")) offMain.push(path);
		exit(drive(top, {
			base: asked.record ? "main" : flag("base") ?? "main", release: asked.release, record: asked.record, local: flags.includes("--local"), offMain,
			reuse: flags.includes("--reuse"), lanesAsked: flag("lanes") ?? "", paths,
		}, made.value));
	}
}
function ownMode(): number {
	const valued = ["base", "paths", "subject", "limit"];
	const strange = flags.filter((f: string): boolean => f != "--dry-run" && !valued.some((name: string): boolean => f.startsWith(`--${name}=`)));
	const listed = flag("paths");
	const given = listed == null ? null : linesOf(listed);
	const limit = (flag("limit") ?? "900").parseFloat();
	if (params.length > 1 || strange.length > 0 || (listed != null && given == null) || !(limit >= 1)) {
		console.error("usage: gate own [--base=<rev> | --paths=<readable file of the changed paths, one per line>] [--subject=<the candidate msc>] [--limit=<seconds a node may run>] [--dry-run]");
		return 2;
	}
	const top = listed == null ? git(["rev-parse", "--show-toplevel"])[0] : cwd();
	const builder = rootBuilder(top);
	if (builder == "") {
		console.error("gate: no ./msc and no msc on PATH");
		return 2;
	}
	const slow = readFile(`${top}/${SUITE_SLOW}`);
	const paths = (given ?? changedSince(flag("base") ?? "main")).filter((path: string): boolean => isFile(`${top}/${path}`));
	return driveOwn({ top, builder, subject: flag("subject") ?? "", slow: slow.ok ? slowEntries(slow.value) : [], limitSecs: limit, dryRun: flags.includes("--dry-run") }, paths);
}
if (params.length > 0 && params[0] == "own") exit(ownMode());
if (params.length > 0 && params[0] == "known") exit(knownMode(params.slice(1)));
if (params.length > 0 && params[0] == "slow") exit(slowMode(params.slice(1)));
const planOnly = flags.includes("--plan");
let mainRoot = flag("main");
const sliceRoot = flag("slice") ?? cwd();
const builder = flag("rerun-with");
const valued = ["main", "slice", "rerun-with", "base", "subject", "limit"];
const strangers = flags.filter((f: string): boolean => f != "--plan" && !valued.some((name: string): boolean => f.startsWith(`--${name}=`)));
if (params.length < 2 || strangers.length > 0) {
	console.error("usage: gate <directory of lane logs> <known-red.json>... [--plan | --main=<checkout of main that ran the reruns> [--slice=<this checkout>] | --rerun-with=<msc> [--base=<ref of main>] [--subject=<candidate>] [--limit=<seconds a run may take>]]");
	exit(2);
}
const dir = params[0];
const known = new Map<string, string[]>();
for (const file of params.slice(1)) readKnown(known, file);
const lanes = readLanes(dir, `${cwd()}/`);
if (lanes.length == 0) throw new Error(`gate: ${dir} holds no lane log`);

const base = flag("base") ?? "main";
const changed = builder == null ? linesOf(`${dir}/changed.paths`) :
	git(["diff", "--name-only", "--no-renames", `${base}...HEAD`]).concat(git(["diff", "--name-only", "--no-renames", "HEAD"])).concat(git(["ls-files", "--others", "--exclude-standard"]));
function rememberedOf(lane: string): string[] {
	return linesOf(`${dir}/${lane}.reruns.cached`) ?? [];
}
function subjectsOf(lane: Lane, changed: string[]): string[] {
	return rerunSubjects(lane.name, notRemembered(lane.name, freshOf(lane, known), changed, rememberedOf(lane.name)), changed);
}
function planOf(changed: string[]): string {
	const plan: string[] = [];
	for (const lane of lanes) {
		const subjects = subjectsOf(lane, changed);
		if (subjects.length > 0) plan.push(`${lane.name}=${rerunsWholeLane(lane.name) ? lane.name : subjects.join(",")}`);
	}
	return plan.join(";");
}
if (planOnly) {
	if (changed == null) throw new Error(`gate: --plan needs ${dir}/changed.paths`);
	console.log(planOf(changed));
	exit(0);
}
let rerunFailure = "";
if (builder != null && changed != null && planOf(changed) != "") {
	const build = ["build", "--colors=off", `-Drerun=${planOf(changed)}`, `-DrerunBase=${git(["merge-base", base, "HEAD"])[0]}`, `-DlaneLimit=${flag("limit") ?? "400"}`];
	const subject = flag("subject");
	if (subject != null) build.push(`-Dsubject=${subject}`);
	build.push("reruns");
	removeAll(`${cwd()}/out/reruns`);
	const ran = execFileCapture(builder, build, cwd());
	if (!ran.ok) rerunFailure = `${builder} ${build.join(" ")} failed: ${(ran.error.output + ran.error.errorOutput).trim()}`;
	if (ran.ok) rerunFailure = mainRerunFailure(cwd());
	mainRoot = `${cwd()}/out/gate-main`;
}
let anyNew = false;
for (const lane of lanes) {
	let onMain = rerunLanes.includes(lane.name) ? linesOf(`${dir}/${lane.name}.reruns.main`) : null;
	let onSlice = rerunLanes.includes(lane.name) ? linesOf(`${dir}/${lane.name}.reruns.slice`) : null;
	const remembered = rememberedOf(lane.name);
	const mainFinished = linesOf(`${dir}/${lane.name}.reruns.main.finished`);
	const sliceFinished = linesOf(`${dir}/${lane.name}.reruns.slice.finished`);
	let finished: Finished | null = mainFinished != null && sliceFinished != null ? { main: mainFinished, slice: sliceFinished } : null;
	let timedOut: string[] = [];
	let unjudged = rerunFailure;
	if (mainRoot != null) {
		if (changed == null) throw new Error(`gate: --main needs ${dir}/changed.paths`);
		const subjects = subjectsOf(lane, changed);
		onMain = null;
		onSlice = null;
		if (subjects.length > 0 && rerunFailure == "") {
			const main = rerunReds(lane.name, mainRoot, subjects);
			const slice = rerunReds(lane.name, sliceRoot, subjects);
			if (!main.ok) unjudged = main.error;
			else if (!slice.ok) unjudged = slice.error;
			else {
				onMain = main.value.names;
				onSlice = slice.value.names;
				finished = { main: main.value.finished, slice: slice.value.finished };
				timedOut = slice.value.timedOut.concat(main.value.timedOut);
			}
		}
	}
	const judged = judge(lane, known, changed, onMain, onSlice, null, remembered, finished);
	const short = shortSubjects(lane.name, judged.owed, finished, changed);
	console.log(summary(lane, judged, `${lane.secs}s`));
	if (unjudged != "") console.log(`  reruns could not judge, so the new reds stay the slice's: ${unjudged}`);
	for (const late of timedOut) console.log(`  triage: ${late}`);
	if (short.length > 0) console.log(`  ${short.join(" ")} finished fewer than two reruns on a side, so its reds stay the slice's`);
	for (const red of judged.owed) console.log(`  new: ${red}`);
	for (const other of judged.others) console.log(`  not the slice's: ${other}`);
	for (const row of judged.fixed) console.log(`  known-now-green: ${row}`);
	if (judged.owed.length > 0) anyNew = true;
}
console.log(`gate: ${anyNew ? "RED" : "GREEN"} (${lanes.map((l): string => l.name).join(", ")})`);
if (anyNew) exit(1);
