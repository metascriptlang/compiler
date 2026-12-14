import { readDir, readFile } from "std/fs";
import { JsonKind } from "std/serialize/json/types";
import { decodeHexString } from "std/core/encoding";

export interface Lane {
	name: string;
	reds: string[];
	secs: number;
	passed: number;
	cases: number;
	counted: boolean;
	xpass: number;
	timed: Timed[];
	unreadTimes: string[];
	explained: Map<string, string[]>;
}

export interface Timed {
	file: string;
	name: string;
	ms: number;
}

export const slowMs = 10000;

export function timedOf(line: string, top: string): Timed | null {
	const cells = line.split("\t");
	const file = cells.length == 5 ? decodeHexString(cells[3]) : "";
	const name = cells.length == 5 ? decodeHexString(cells[4]) : "";
	if (cells.length != 5 || !digits(cells[1]) || file == "" || name == "") return null;
	return { file: file.startsWith(top) ? file.substring(top.length) : file, name, ms: Number(cells[1]) };
}

export function plain(text: string): string {
	const parts = text.split("\x1b[");
	for (let i = 1; i < parts.length; i++) parts[i] = parts[i].substring(parts[i].indexOf("m") + 1);
	return parts.join("");
}

export function between(line: string, head: string, tail: string): string | null {
	if (!line.startsWith(head)) return null;
	const end = line.indexOf(tail, head.length);
	return end < 0 ? null : line.substring(head.length, end);
}

// hcr's cases are all named hcr…, so a `FAIL <check>: <case>: …` line naming none is the IC runner's, printed inside an IC
// oracle's output, and its red is `<check>: <case>`, which reruns in seconds where the oracle takes 15-22 min
export function icRed(line: string): string | null {
	if (!line.startsWith("FAIL ") || line.startsWith("FAIL hcr")) return null;
	const first = line.indexOf(": ", 5);
	const second = first < 0 ? -1 : line.indexOf(":", first + 2);
	return second < 0 ? null : line.substring(5, second);
}

export function isIcOracle(red: string): boolean {
	return red.startsWith("hcrIcOracle");
}

// An IC oracle's red is explained by the IC FAIL lines its own output printed, when that output ran to the IC runner's
// summary on those failures alone; an oracle red with no such line, or with any other failure signal, is not
function oracleExplanations(lines: string[]): Map<string, string[]> {
	const explained = new Map<string, string[]>();
	let ic: string[] = [];
	let summed = false;
	let clean = true;
	for (const line of lines) {
		const own = icRed(line);
		if (own != null) {
			if (!ic.includes(own)) ic.push(own);
			continue;
		}
		if (line.startsWith("ic: ") && line.includes(" failed")) summed = true;
		if (line.startsWith("TIMEOUT after ") || line.startsWith("(exit 137)") || line.startsWith("(exit 143)") || line.includes("no result")) clean = false;
		if (!line.startsWith("ok   hcr") && !line.startsWith("FAIL hcr")) continue;
		const oracle = line.startsWith("FAIL ") ? between(line, "FAIL ", ":") : null;
		if (oracle != null && isIcOracle(oracle) && ic.length > 0 && summed && clean) explained.set(oracle, ic);
		ic = [];
		summed = false;
		clean = true;
	}
	return explained;
}

export function redsOf(lane: string, lines: string[], top: string): string[] {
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
		} else if (lane == "hcr") {
			red = icRed(line) ?? between(line, "FAIL ", ":");
		} else if (lane == "guard" || lane == "lsp") {
			red = between(line, "FAIL ", ":");
		} else if (lane == "toolchain") {
			if (line.startsWith("FAIL matrix ")) red = line.substring(12);
		} else if (lane == "solana") {
			red = between(line, "FAIL solana ", ":");
		} else if (lane == "tools") {
			for (const kind of [": bash -n", ": self-test", ": check", ": run"]) {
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
		} else if (lane == "wasmmix") {
			if (line.startsWith("  FAIL ")) red = line.substring(7);
			else if (line.startsWith("wasmmix setup: ")) red = line;
			else if (line.startsWith("unit ") && line.includes(":")) {
				const rest = line.substring(5);
				const tail = rest.substring(rest.indexOf(":") + 1).trim();
				if (tail == "" || (tail.startsWith("Tests ") && tail.includes("failed"))) red = rest.substring(0, rest.indexOf(":"));
			}
		} else if (lane == "fmt") {
			for (const kind of ["LOSSY ", "UNSTABLE ", "NO-FMT ", "UNREADABLE "]) {
				const end = line.indexOf(".ms");
				if (line.startsWith(kind) && end > 0) red = line.substring(kind.length, end + 3);
			}
		}
		if (red != null && !reds.includes(red)) reds.push(red);
	}
	if (lane == "toolchain" && !lines.includes("matrix: complete")) {
		reds.push("setup: incomplete toolchain matrix");
	}
	return reds;
}

export function trailer(lines: string[], key: string): number | null {
	for (let i = lines.length - 1; i >= 0 && i >= lines.length - 6; i--) {
		if (lines[i].startsWith(`${key}=`)) return Number(lines[i].substring(key.length + 1));
	}
	return null;
}

export const rerunLanes = ["corpus", "san", "tsan", "guard", "hcr", "lsp", "tests", "suite", "wasmmix"];
export const rerunCount = 3;

export function mainRerunFailure(root: string): string {
	const path = `${root}/out/reruns/main.log`;
	const log = readFile(path);
	return log.ok && log.value.trimEnd().endsWith("\nRC=0\nEND") ? "" : `the reruns in main's checkout did not finish, see ${path}`;
}

export function linesOf(path: string): string[] | null {
	const text = readFile(path);
	return text.ok ? text.value.split("\n").filter((line: string): boolean => line != "") : null;
}

export function subjectOf(lane: string, red: string): string {
	if (lane == "tests" || lane == "suite") return red.split(" > ")[0];
	const cell = red.endsWith("]") ? red.lastIndexOf(" [") : -1;
	return cell < 0 ? red : red.substring(0, cell);
}

export function rerunsWholeLane(lane: string): boolean {
	return lane == "lsp";
}

export function rerunJudges(lane: string, red: string, changed: string[]): boolean {
	if (red.endsWith("no result") || red.includes("no named failure") || red == "timed out" || red.startsWith("setup:") || red.startsWith("self-host: ") || red.startsWith("wasmmix setup: ")) return false;
	if (lane == "wasmmix" && red.endsWith(".ms")) return false;
	if (lane == "hcr" && isIcOracle(red)) return false;
	const subject = subjectOf(lane, red);
	if (subject == "" || (!rerunsWholeLane(lane) && (subject.includes(",") || subject.includes(";")))) return false;
	return !changed.some((path: string): boolean => path.includes(subject));
}

export function rerunSubjects(lane: string, fresh: string[], changed: string[]): string[] {
	const subjects: string[] = [];
	if (!rerunLanes.includes(lane)) return subjects;
	for (const red of fresh) {
		if (rerunJudges(lane, red, changed) && !subjects.includes(subjectOf(lane, red))) subjects.push(subjectOf(lane, red));
	}
	return subjects.sort();
}

// finished: a subject once for each rerun that ran it to the end; a rerun that timed out is named and counts for nothing
export interface Reruns {
	names: string[];
	finished: string[];
	timedOut: string[];
}

export function rerunReds(lane: string, root: string, subjects: string[]): Result<Reruns, string> {
	const names: string[] = [];
	const finished: string[] = [];
	const timedOut: string[] = [];
	for (let run = 1; run <= rerunCount; run++) {
		const path = `${root}/out/reruns/${lane}.${run}.log`;
		const text = readFile(path);
		if (!text.ok) return Result.err(`${path} is missing`);
		const lines = plain(text.value).split("\n");
		const rc = trailer(lines, "RC");
		if (rc == null) return Result.err(`${path} has no RC trailer`);
		const late = lines.find((line: string): boolean => line.startsWith("TIMEOUT after "));
		if (late != null) {
			timedOut.push(`run ${run} in ${root} timed out after ${late.substring("TIMEOUT after ".length).split(",")[0]}`);
			continue;
		}
		const reds = redsOf(lane, lines, `${root}/`);
		if (rc != 0 && reds.length == 0) return Result.err(`${path}: exit ${rc} with no named failure`);
		for (const subject of subjects) if (text.value.includes(subject)) finished.push(subject);
		for (const red of reds) names.push(red);
	}
	return Result.ok({ names, finished, timedOut });
}

export interface Finished {
	main: string[];
	slice: string[];
}

function finishedRuns(finished: string[] | null, subject: string): number {
	return finished == null ? rerunCount : finished.filter((s: string): boolean => s == subject).length;
}

// the subjects of the rerun reds that ran in fewer than two finished reruns on a side, whose reds stay the slice's
export function shortSubjects(lane: string, reds: string[], finished: Finished | null, changed: string[] | null): string[] {
	const short: string[] = [];
	if (finished == null) return short;
	for (const red of reds) {
		if (!rerunWanted(lane, red, changed)) continue;
		const subject = subjectOf(lane, red);
		if ((finishedRuns(finished.main, subject) < 2 || finishedRuns(finished.slice, subject) < 2) && !short.includes(subject)) short.push(subject);
	}
	return short.sort();
}

export const redOnMainBefore = "red on main in an earlier gate of this main";

export function mainRedsPath(dir: string, tree: string, lane: string): string {
	return `${dir}/${tree}.red.${lane}`;
}

export function rerunWanted(lane: string, red: string, changed: string[] | null): boolean {
	return changed != null && rerunLanes.includes(lane) && rerunJudges(lane, red, changed);
}

export function notRemembered(lane: string, fresh: string[], changed: string[], remembered: string[]): string[] {
	return fresh.filter((red: string): boolean => !(remembered.includes(red) && rerunWanted(lane, red, changed)));
}

// a red is main's when one finished rerun of main shows it, and not the slice's when fewer than two finished reruns of it do
export function notTheSlices(red: string, onMain: string[], onSlice: string[], mainRuns: number = rerunCount, sliceRuns: number = rerunCount): string | null {
	const main = onMain.filter((name: string): boolean => name == red).length;
	const slice = onSlice.filter((name: string): boolean => name == red).length;
	if (main > 0) return `red on main ${main}/${mainRuns}`;
	return slice < 2 ? `red ${slice}/${sliceRuns} on this candidate, 0/${mainRuns} on main` : null;
}

export function digits(text: string): boolean {
	if (text == "") return false;
	for (let i = 0; i < text.length; i++) if (text[i] < "0" || text[i] > "9") return false;
	return true;
}

export function casesOf(lane: string, lines: string[]): number[] {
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
		} else if (lane == "wasmmix") {
			const tally = line.startsWith("wasmmix: ") && line.endsWith(" pass") ? line.substring(9, line.length - 5).split("/") : [];
			if (tally.length == 2 && digits(tally[0]) && digits(tally[1])) {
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

export function xpassOf(lines: string[]): number {
	let count: number = 0;
	for (const line of lines) {
		const words = line.split(" ");
		if (words.length > 2 && words[words.length - 1] == "xpass" && digits(words[words.length - 2])) count = Number(words[words.length - 2]);
	}
	return count;
}

export function readKnown(known: Map<string, string[]>, path: string): void {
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

export function addLog(lanes: Lane[], entry: string, content: string, top: string): void {
	const name = entry.split(".")[0];
	const lines = plain(content).split("\n");
	let lane = lanes.find((l: Lane): boolean => l.name == name);
	if (lane == null) {
		lane = { name, reds: [], secs: 0, passed: 0, cases: 0, counted: false, xpass: 0, timed: [], unreadTimes: [], explained: new Map<string, string[]>() };
		lanes.push(lane);
	}
	const rc = trailer(lines, "RC");
	const secs = trailer(lines, "SECS");
	const part = entry.substring(0, entry.length - 4);
	const reds = redsOf(name, lines, top);
	const tally = casesOf(name, lines);
	if (tally.length == 2) {
		lane.passed += tally[0];
		lane.cases += tally[1];
		lane.counted = true;
	}
	lane.xpass += xpassOf(content.split("\n"));
	if (name == "hcr") for (const [oracle, ic] of oracleExplanations(lines)) lane.explained.set(oracle, ic);
	if (name == "tests") {
		for (const line of lines) {
			if (!line.startsWith("TESTTIME\t")) continue;
			const timed = timedOf(line, top);
			if (timed == null) lane.unreadTimes.push(line);
			else lane.timed.push(timed);
		}
	}
	if (lines.some((line: string): boolean => line.startsWith("TIMEOUT after "))) reds.push("timed out");
	if (rc == null || secs == null) {
		reds.push(`${part}: the log has no RC and SECS trailer`);
	} else {
		if (secs > lane.secs) lane.secs = secs;
		if (rc != 0 && reds.length == 0) reds.push(name == "build" ? "build" : name == "crypto" ? "crypto setup" : name == "wasmmix" ? `wasmmix setup: exit ${rc} with no named failure` : `${part}: exit ${rc} with no named failure`);
	}
	for (const red of reds) if (!lane.reds.includes(red)) lane.reds.push(red);
}

export function readLanes(dir: string, top: string): Lane[] {
	const lanes: Lane[] = [];
	for (const entry of readDir(dir).sort()) {
		if (!entry.endsWith(".log") || entry.startsWith(".")) continue;
		const text = readFile(`${dir}/${entry}`);
		if (!text.ok) throw new Error(`gate: cannot read ${dir}/${entry}`);
		addLog(lanes, entry, text.value, top);
	}
	return lanes;
}

export interface Scope {
	only: string[];
	tiers: string[] | null;
	raiser: boolean;
}

export function scopeKnown(lane: string, rows: string[], scope: Scope): string[] {
	const tiers = lane == "tests" ? scope.tiers : null;
	return rows.filter((row: string): boolean => {
		const bracket = row.indexOf(" [");
		const program = bracket < 0 ? row : row.substring(0, bracket);
		const open = row.lastIndexOf("[");
		const close = open < 0 ? -1 : row.indexOf("]", open);
		const cell = open < 0 ? row : row.substring(open + 1, close < 0 ? row.length : close);
		if (lane == "corpus" && !scope.raiser && cell == "raiser") return false;
		if (tiers != null) {
			const arrow = row.indexOf(" > ");
			const file = arrow < 0 ? row : row.substring(0, arrow);
			if (!tiers.some((tier: string): boolean => file == tier || (tier.endsWith("/index.ms") && file.startsWith(tier.substring(0, tier.length - 8))))) return false;
		}
		return scope.only.length == 0 || scope.only.includes(program);
	});
}

export function steady(flaky: string[], name: string): boolean {
	const cell = name.endsWith("]") ? name.lastIndexOf(" [") : -1;
	return !flaky.includes(name) && (cell < 0 || !flaky.includes(name.substring(0, cell)));
}

function listedOf(lane: Lane, known: Map<string, string[]>, scope: Scope | null): string[] {
	const flaky = known.get("flaky") ?? [];
	const rows = known.get(lane.name) ?? [];
	return (scope == null ? rows : scopeKnown(lane.name, rows, scope)).filter((row: string): boolean => steady(flaky, row));
}

export function freshOf(lane: Lane, known: Map<string, string[]>, scope: Scope | null = null): string[] {
	const flaky = known.get("flaky") ?? [];
	const listed = listedOf(lane, known, scope);
	return lane.reds.filter((red: string): boolean => steady(flaky, red) && !listed.includes(red)).sort();
}

export interface Judged {
	reds: string[];
	fresh: string[];
	owed: string[];
	others: string[];
	fixed: string[];
	flakes: string[];
	slow: string[];
}

export function judge(lane: Lane, known: Map<string, string[]>, changed: string[] | null, onMain: string[] | null, onSlice: string[] | null, scope: Scope | null = null, remembered: string[] = [], finished: Finished | null = null): Judged {
	const flaky = known.get("flaky") ?? [];
	const listed = listedOf(lane, known, scope);
	const reds = lane.reds.filter((red: string): boolean => steady(flaky, red)).sort();
	const fresh = freshOf(lane, known, scope);
	if ((onMain == null) != (onSlice == null)) throw new Error(`gate: ${lane.name} has the reruns of one side only`);
	if (onMain != null && changed == null) throw new Error(`gate: ${lane.name} has reruns and the changed paths are missing`);
	const owed: string[] = [];
	const others: string[] = [];
	for (const red of fresh) {
		let why: string | null = null;
		const wanted = rerunWanted(lane.name, red, changed);
		if (wanted && remembered.includes(red)) why = redOnMainBefore;
		else if (wanted && onMain != null && onSlice != null && !shortSubjects(lane.name, [red], finished, changed).includes(subjectOf(lane.name, red))) {
			const subject = subjectOf(lane.name, red);
			why = notTheSlices(red, onMain, onSlice, finishedRuns(finished == null ? null : finished.main, subject), finishedRuns(finished == null ? null : finished.slice, subject));
		}
		if (why == null) owed.push(red);
		else others.push(`${red} (${why})`);
	}
	for (const red of owed.slice()) {
		const ic = lane.explained.get(red);
		if (ic == null || !ic.every((one: string): boolean => others.some((other: string): boolean => other.startsWith(`${one} (`)))) continue;
		owed.splice(owed.indexOf(red), 1);
		others.push(`${red} (its IC failures ${ic.join(", ")} are not the slice's)`);
	}
	return {
		reds, fresh, owed, others,
		fixed: listed.filter((row: string): boolean => !reds.includes(row)).sort(),
		flakes: lane.reds.filter((red: string): boolean => !steady(flaky, red)).sort(),
		slow: slowOf(lane, changed),
	};
}

export function slowOf(lane: Lane, changed: string[] | null): string[] {
	if (changed == null) return [];
	const slow = lane.timed.filter((t: Timed): boolean => t.ms >= slowMs && changed.includes(t.file));
	const rows = slow.sort((a: Timed, b: Timed): number => b.ms - a.ms).map((t: Timed): string => `${t.file} > ${t.name} ${Math.floor(t.ms / 1000)}s`);
	return rows.concat(lane.unreadTimes.map((row: string): string => `unreadable TESTTIME row: ${row}`));
}

export function summary(lane: Lane, j: Judged, took: string): string {
	let line = `gate: ${lane.name} ${took} · ${j.reds.length} red · ${j.reds.length - j.fresh.length} known · ${j.owed.length} new`;
	if (j.others.length > 0) line += ` · ${j.others.length} not the slice's`;
	if (j.fixed.length > 0) line += ` · ${j.fixed.length} known-now-green (${j.fixed.slice(0, 3).join(", ")})`;
	if (lane.xpass > 0) line += ` · ${lane.xpass} xpass`;
	if (j.flakes.length > 0) line += ` · ${j.flakes.length} flaky (${j.flakes.slice(0, 3).join(", ")})`;
	if (lane.counted) line += ` · ${lane.passed}/${lane.cases} case`;
	for (const row of j.slow) line += `\n  slow: ${row}`;
	return line;
}

test "known rows outside what a lane ran are not counted as green: a narrowed program list, the tiers kept, the raiser cell" {
	const rows = ["a [c]", "a [raiser]", "b [c]", "b [js] late", "src/test/c/x.ms > t", "src/test/js/index.ms > u", "src/test/helpers.ms > v"];
	assert scopeKnown("corpus", rows.slice(0, 4), { only: [], tiers: null, raiser: false }).join("|") == "a [c]|b [c]|b [js] late";
	assert scopeKnown("corpus", rows.slice(0, 4), { only: ["a"], tiers: null, raiser: true }).join("|") == "a [c]|a [raiser]";
	assert scopeKnown("san", rows.slice(0, 4), { only: ["b"], tiers: null, raiser: false }).join("|") == "b [c]|b [js] late";
	assert scopeKnown("tests", rows.slice(4), { only: [], tiers: ["src/test/c/index.ms", "src/test/helpers.ms"], raiser: false }).join("|") == "src/test/c/x.ms > t|src/test/helpers.ms > v";
	assert scopeKnown("tests", rows.slice(4), { only: [], tiers: null, raiser: false }).length == 3;
	assert scopeKnown("suite", rows.slice(4), { only: [], tiers: ["src/test/c/index.ms"], raiser: false }).length == 3;
}
