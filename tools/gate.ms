import { argv, cwd, execFileCapture, exit } from "std/process";
import { isDir, isFile, readDir, readDirNames, readFile, removeAll, writeFile } from "std/fs";
import { Ask, choose, routeOf } from "./gate/select";
import { formatKnown, heldRows, unapprovedRows } from "./gate/known";
import { JsonKind, JsonValue } from "std/serialize/json/types";

interface Lane {
	name: string;
	reds: string[];
	secs: number;
	passed: number;
	cases: number;
	counted: boolean;
	xpass: number;
}

function plain(text: string): string {
	const parts = text.split("\x1b[");
	for (let i = 1; i < parts.length; i++) parts[i] = parts[i].substring(parts[i].indexOf("m") + 1);
	return parts.join("");
}

function between(line: string, head: string, tail: string): string | null {
	if (!line.startsWith(head)) return null;
	const end = line.indexOf(tail, head.length);
	return end < 0 ? null : line.substring(head.length, end);
}

function redsOf(lane: string, lines: string[], top: string): string[] {
	const reds: string[] = [];
	let file = "";
	for (const line of lines) {
		let red: string | null = null;
		if (lane == "boundary" || lane == "cache") {
			red = between(line, "FAIL  ", "  expected=");
			const setup = between(line, `${lane}: setup step failed: `, " (root ");
			if (setup != null) red = `setup: ${setup}`;
		} else if (lane == "suite" || lane == "tests") {
			if (line.startsWith("NORESULT ")) red = line.substring(9);
			else if (line.startsWith(" FAIL  ")) file = line.substring(7).startsWith(top) ? line.substring(7 + top.length) : line.substring(7);
			else if (line.startsWith("  × ")) red = `${file} > ${line.substring(4)}`;
		} else if (lane == "corpus" || lane == "san" || lane == "tsan") {
			const mark = line.indexOf("✗ FAIL ");
			const close = line.indexOf("]", mark);
			if (mark >= 0 && close > mark && line.substring(0, mark).trim() == "") red = line.substring(mark + 7, close + 1);
		} else if (lane == "guard" || lane == "hcr" || lane == "lsp") {
			red = between(line, "FAIL ", ":");
		} else if (lane == "solana") {
			red = between(line, "FAIL solana ", ":");
		} else if (lane == "tools") {
			for (const kind of [": bash -n", ": self-test", ": check"]) {
				if (line.startsWith("FAIL ") && line.endsWith(kind)) red = line.substring(5, line.length - kind.length);
			}
		} else if (lane == "build") {
			if (line.startsWith("FAIL self-host: ")) {
				const note = line.endsWith(")") ? line.lastIndexOf(" (") : line.length;
				if (note > 5) red = line.substring(5, note);
			}
		} else if (lane == "crypto") {
			const words = line.startsWith("RED ") ? line.substring(4).trim().split(" ") : [];
			if (words.length > 2) red = `${words[0]} ${words[1]}`;
		} else if (lane == "fmt") {
			for (const kind of ["LOSSY ", "UNSTABLE ", "NO-FMT ", "UNREADABLE "]) {
				const end = line.indexOf(".ms");
				if (line.startsWith(kind) && end > 0) red = line.substring(kind.length, end + 3);
			}
		}
		if (red != null && !reds.includes(red)) reds.push(red);
	}
	return reds;
}

function trailer(lines: string[], key: string): number | null {
	for (let i = lines.length - 1; i >= 0 && i >= lines.length - 6; i--) {
		if (lines[i].startsWith(`${key}=`)) return Number(lines[i].substring(key.length + 1));
	}
	return null;
}

const rerunLanes = ["corpus", "san", "tsan", "guard", "hcr", "lsp", "tests", "suite"];
const rerunCount = 3;

function linesOf(path: string): string[] | null {
	const text = readFile(path);
	return text.ok ? text.value.split("\n").filter((line: string): boolean => line != "") : null;
}

function subjectOf(lane: string, red: string): string {
	if (lane == "tests" || lane == "suite") return red.split(" > ")[0];
	const cell = red.endsWith("]") ? red.lastIndexOf(" [") : -1;
	return cell < 0 ? red : red.substring(0, cell);
}

function rerunsWholeLane(lane: string): boolean {
	return lane == "lsp";
}

function rerunJudges(lane: string, red: string, changed: string[]): boolean {
	if (red.endsWith("no result") || red.includes("no named failure") || red == "timed out" || red.startsWith("setup:") || red.startsWith("self-host: ")) return false;
	const subject = subjectOf(lane, red);
	if (subject == "" || (!rerunsWholeLane(lane) && (subject.includes(",") || subject.includes(";")))) return false;
	return !changed.some((path: string): boolean => path.includes(subject));
}

function rerunSubjects(lane: string, fresh: string[], changed: string[]): string[] {
	const subjects: string[] = [];
	if (!rerunLanes.includes(lane)) return subjects;
	for (const red of fresh) {
		if (rerunJudges(lane, red, changed) && !subjects.includes(subjectOf(lane, red))) subjects.push(subjectOf(lane, red));
	}
	return subjects.sort();
}

function rerunReds(lane: string, root: string, subjects: string[]): Result<string[], string> {
	const names: string[] = [];
	for (let run = 1; run <= rerunCount; run++) {
		const path = `${root}/out/reruns/${lane}.${run}.log`;
		const text = readFile(path);
		if (!text.ok) return Result.err(`${path} is missing`);
		const lines = plain(text.value).split("\n");
		const rc = trailer(lines, "RC");
		if (rc == null) return Result.err(`${path} has no RC trailer`);
		if (lines.some((line: string): boolean => line.startsWith("TIMEOUT after "))) return Result.err(`${path} timed out`);
		const reds = redsOf(lane, lines, `${root}/`);
		if (rc != 0 && reds.length == 0) return Result.err(`${path}: exit ${rc} with no named failure`);
		for (const subject of subjects) {
			if (!text.value.includes(subject)) return Result.err(`${path} never ran ${subject}`);
		}
		for (const red of reds) names.push(red);
	}
	return Result.ok(names);
}

function notTheSlices(red: string, onMain: string[], onSlice: string[]): string | null {
	const main = onMain.filter((name: string): boolean => name == red).length;
	const slice = onSlice.filter((name: string): boolean => name == red).length;
	if (main > 0) return `red on main ${main}/${rerunCount}`;
	return slice < 2 ? `red ${slice}/${rerunCount} on this candidate, 0/${rerunCount} on main` : null;
}

function digits(text: string): boolean {
	if (text == "") return false;
	for (let i = 0; i < text.length; i++) if (text[i] < "0" || text[i] > "9") return false;
	return true;
}

function casesOf(lane: string, lines: string[]): number[] {
	let passed: number = 0;
	let cases: number = 0;
	let counted = false;
	for (const line of lines) {
		const words = line.split(" ").filter((word: string): boolean => word != "");
		if (lane == "corpus" || lane == "san" || lane == "tsan") {
			if (words.length > 4 && !line.startsWith(" ") && digits(words[0]) && words[1] == "pass" && words[2] == "·" && digits(words[3]) && words[4].startsWith("fail")) {
				passed = Number(words[0]);
				cases = passed + Number(words[3]);
				counted = true;
			}
		} else if (lane == "crypto") {
			const tally = line.startsWith("suite: ") && line.endsWith(" tests passed") ? line.substring(line.lastIndexOf(" cells green, ") + 14, line.length - 13).split("/") : [];
			if (line.includes(" cells green, ") && tally.length == 2 && digits(tally[0]) && digits(tally[1])) {
				passed = Number(tally[0]);
				cases = Number(tally[1]);
				counted = true;
			}
		} else if (lane == "suite" || lane == "tests") {
			if (words.length > 1 && words[0] == "Tests" && digits(words[1].substring(0, 1))) {
				for (let i = 2; i < words.length; i++) if (words[i] == "passed" && digits(words[i - 1])) passed += Number(words[i - 1]);
				const total = line.endsWith(")") ? line.substring(line.lastIndexOf("(") + 1, line.length - 1) : "";
				if (digits(total)) cases += Number(total);
				counted = cases > 0;
			}
		}
	}
	return counted ? [passed, cases] : [];
}

function xpassOf(lines: string[]): number {
	let count: number = 0;
	for (const line of lines) {
		const words = line.split(" ");
		if (words.length > 2 && words[words.length - 1] == "xpass" && digits(words[words.length - 2])) count = Number(words[words.length - 2]);
	}
	return count;
}

function readKnown(known: Map<string, string[]>, path: string): void {
	const text = readFile(path);
	if (!text.ok) throw new Error(`gate: cannot read ${path}`);
	const parsed = JSON.parseValue(text.value);
	if (!parsed.ok || parsed.value.kind != JsonKind.Object) throw new Error(`gate: ${path} is not a JSON object of lanes`);
	for (let i = 0; i < parsed.value.keys.length; i++) {
		const rows = parsed.value.values[i];
		if (rows.kind != JsonKind.Object) throw new Error(`gate: ${path}: lane ${parsed.value.keys[i]} is not an object of rows`);
		known.set(parsed.value.keys[i], (known.get(parsed.value.keys[i]) ?? []).concat(rows.keys));
	}
}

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

const params = argv.slice(1).filter((a: string): boolean => !a.startsWith("--"));
const flags = argv.slice(1).filter((a: string): boolean => a.startsWith("--"));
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
if (params.length > 0 && params[0] == "lanes") {
	const asked: Ask = { release: flags.includes("--release"), record: flags.includes("--record"), full: flags.includes("--full"), lanes: listFlag("lanes"), added: listFlag("with"), programs: listFlag("programs") };
	const top = git(["rev-parse", "--show-toplevel"])[0];
	const given = flag("paths");
	const made = choose(given == null ? changedSince(flag("base") ?? "main") : linesOf(given) ?? [], asked, corpusPrograms(`${top}/src/test/corpus/programs`));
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
	exit(0);
}
if (params.length > 0 && params[0] == "known") exit(knownMode(params.slice(1)));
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
const lanes: Lane[] = [];
for (const entry of readDir(dir).sort()) {
	if (!entry.endsWith(".log") || entry.startsWith(".")) continue;
	const name = entry.split(".")[0];
	const text = readFile(`${dir}/${entry}`);
	if (!text.ok) throw new Error(`gate: cannot read ${dir}/${entry}`);
	const lines = plain(text.value).split("\n");
	let lane = lanes.find((l: Lane): boolean => l.name == name);
	if (lane == null) {
		lane = { name, reds: [], secs: 0, passed: 0, cases: 0, counted: false, xpass: 0 };
		lanes.push(lane);
	}
	const rc = trailer(lines, "RC");
	const secs = trailer(lines, "SECS");
	const part = entry.substring(0, entry.length - 4);
	const reds = redsOf(name, lines, `${cwd()}/`);
	const tally = casesOf(name, lines);
	if (tally.length == 2) {
		lane.passed += tally[0];
		lane.cases += tally[1];
		lane.counted = true;
	}
	lane.xpass += xpassOf(text.value.split("\n"));
	if (lines.some((line: string): boolean => line.startsWith("TIMEOUT after "))) reds.push("timed out");
	if (rc == null || secs == null) {
		reds.push(`${part}: the log has no RC and SECS trailer`);
	} else {
		if (secs > lane.secs) lane.secs = secs;
		if (rc != 0 && reds.length == 0) reds.push(name == "build" ? "build" : name == "crypto" ? "crypto setup" : `${part}: exit ${rc} with no named failure`);
	}
	for (const red of reds) if (!lane.reds.includes(red)) lane.reds.push(red);
}
if (lanes.length == 0) throw new Error(`gate: ${dir} holds no lane log`);

const flaky = known.get("flaky") ?? [];
function steady(name: string): boolean {
	const cell = name.endsWith("]") ? name.lastIndexOf(" [") : -1;
	return !flaky.includes(name) && (cell < 0 || !flaky.includes(name.substring(0, cell)));
}
function firstThree(names: string[]): string {
	return names.slice(0, 3).join(", ");
}

const base = flag("base") ?? "main";
const changed = builder == null ? linesOf(`${dir}/changed.paths`) :
	git(["diff", "--name-only", "--no-renames", `${base}...HEAD`]).concat(git(["diff", "--name-only", "--no-renames", "HEAD"])).concat(git(["ls-files", "--others", "--exclude-standard"]));
function freshOf(lane: Lane): string[] {
	const listed = (known.get(lane.name) ?? []).filter(steady);
	return lane.reds.filter(steady).filter((red: string): boolean => !listed.includes(red)).sort();
}
function planOf(changed: string[]): string {
	const plan: string[] = [];
	for (const lane of lanes) {
		const subjects = rerunSubjects(lane.name, freshOf(lane), changed);
		if (subjects.length > 0) plan.push(`${lane.name}=${rerunsWholeLane(lane.name) ? lane.name : subjects.join(",")}`);
	}
	return plan.join(";");
}
if (planOnly) {
	if (changed == null) throw new Error(`gate: --plan needs ${dir}/changed.paths`);
	console.log(planOf(changed));
	exit(0);
}
if (builder != null && changed != null && planOf(changed) != "") {
	const build = ["build", "--colors=off", `-Drerun=${planOf(changed)}`, `-DrerunBase=${git(["merge-base", base, "HEAD"])[0]}`, `-DlaneLimit=${flag("limit") ?? "400"}`];
	const subject = flag("subject");
	if (subject != null) build.push(`-Dsubject=${subject}`);
	build.push("reruns");
	removeAll(`${cwd()}/out/reruns`);
	const ran = execFileCapture(builder, build, cwd());
	if (!ran.ok) console.log(`gate: ${builder} ${build.join(" ")} failed: ${(ran.error.output + ran.error.errorOutput).trim()}`);
	const onMainLog = linesOf(`${cwd()}/out/reruns/main.log`);
	if (onMainLog != null && trailer(onMainLog, "RC") != 0) console.log(`gate: the reruns in main's checkout did not finish, see ${cwd()}/out/reruns/main.log`);
	mainRoot = `${cwd()}/out/gate-main`;
}
let anyNew = false;
for (const lane of lanes) {
	const listed = (known.get(lane.name) ?? []).filter(steady);
	const reds = lane.reds.filter(steady).sort();
	const flakes = lane.reds.filter((red: string): boolean => !steady(red)).sort();
	const fresh = freshOf(lane);
	const fixed = listed.filter((row: string): boolean => !reds.includes(row)).sort();
	let onMain = rerunLanes.includes(lane.name) ? linesOf(`${dir}/${lane.name}.reruns.main`) : null;
	let onSlice = rerunLanes.includes(lane.name) ? linesOf(`${dir}/${lane.name}.reruns.slice`) : null;
	let unjudged = "";
	if (mainRoot != null) {
		if (changed == null) throw new Error(`gate: --main needs ${dir}/changed.paths`);
		const subjects = rerunSubjects(lane.name, fresh, changed);
		onMain = null;
		onSlice = null;
		if (subjects.length > 0) {
			const main = rerunReds(lane.name, mainRoot, subjects);
			const slice = rerunReds(lane.name, sliceRoot, subjects);
			if (!main.ok) unjudged = main.error;
			else if (!slice.ok) unjudged = slice.error;
			else {
				onMain = main.value;
				onSlice = slice.value;
			}
		}
	}
	if ((onMain == null) != (onSlice == null)) throw new Error(`gate: ${lane.name} has the reruns of one side only`);
	const owed: string[] = [];
	const others: string[] = [];
	for (const red of fresh) {
		let why: string | null = null;
		if (onMain != null && onSlice != null) {
			if (changed == null) throw new Error(`gate: ${lane.name} has reruns and ${dir}/changed.paths is missing`);
			if (rerunJudges(lane.name, red, changed)) why = notTheSlices(red, onMain, onSlice);
		}
		if (why == null) owed.push(red);
		else others.push(`${red} (${why})`);
	}
	let line = `gate: ${lane.name} ${lane.secs}s · ${reds.length} red · ${reds.length - fresh.length} known · ${owed.length} new`;
	if (others.length > 0) line += ` · ${others.length} not the slice's`;
	if (fixed.length > 0) line += ` · ${fixed.length} known-now-green (${firstThree(fixed)})`;
	if (lane.xpass > 0) line += ` · ${lane.xpass} xpass`;
	if (flakes.length > 0) line += ` · ${flakes.length} flaky (${firstThree(flakes)})`;
	if (lane.counted) line += ` · ${lane.passed}/${lane.cases} case`;
	console.log(line);
	if (unjudged != "") console.log(`  reruns could not judge, so the new reds stay the slice's: ${unjudged}`);
	for (const red of owed) console.log(`  new: ${red}`);
	for (const other of others) console.log(`  not the slice's: ${other}`);
	for (const row of fixed) console.log(`  known-now-green: ${row}`);
	if (owed.length > 0) anyNew = true;
}
console.log(`gate: ${anyNew ? "RED" : "GREEN"} (${lanes.map((l: Lane): string => l.name).join(", ")})`);
if (anyNew) exit(1);
